#!/usr/bin/env bash
# Requires Bash and Python 3. Each run creates new business test data.
set +x
set -Eeuo pipefail

PYTHON=''
for candidate in python python3; do
    if command -v "$candidate" >/dev/null 2>&1 &&
       "$candidate" -c 'import sys; assert sys.version_info.major == 3' >/dev/null 2>&1; then
        PYTHON="$candidate"
        break
    fi
done
[[ -n "$PYTHON" ]] || { echo '[FAIL] Python 3 is required' >&2; exit 1; }

user_password="${AUTH_TEST_PASSWORD-}"
admin_password="${AUTH_TEST_ADMIN_PASSWORD-}"
unset AUTH_TEST_PASSWORD AUTH_TEST_ADMIN_PASSWORD
trap 'unset user_password admin_password' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ -z "$user_password" ]]; then
    if ! IFS= read -r -s \
        -p "Password for ${AUTH_TEST_USERNAME:-demo-user}: " user_password; then
        printf '\n[FAIL] Password input cancelled\n' >&2
        exit 1
    fi
    user_password=${user_password%$'\r'}
    printf '\n'
fi

if [[ -z "$admin_password" ]]; then
    if ! IFS= read -r -s \
        -p "Password for ${AUTH_TEST_ADMIN_USERNAME:-demo-admin}: " admin_password; then
        printf '\n[FAIL] Password input cancelled\n' >&2
        exit 1
    fi
    admin_password=${admin_password%$'\r'}
    printf '\n'
fi

MSYS2_ENV_CONV_EXCL='MESSAGE_USER_PASSWORD;MESSAGE_ADMIN_PASSWORD' \
MESSAGE_USER_PASSWORD="$user_password" MESSAGE_ADMIN_PASSWORD="$admin_password" \
"$PYTHON" - <<'PY'
import json
import math
import os
import re
import sys
import time
import uuid
from decimal import Decimal
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import Request, build_opener, ProxyHandler, HTTPRedirectHandler

step = 'SETUP'

def check(condition, message):
    if not condition:
        raise AssertionError(message)

def passed(message):
    print('[PASS] ' + message, flush=True)

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

base = os.environ.get('BASE_URL', 'http://localhost:8080').rstrip('/')
opener = build_opener(ProxyHandler({}), NoRedirect())

def call(label, method, path, expected=200, token=None, body=None, quiet=False):
    global step
    step = label
    headers = {'Accept': 'application/json'}
    data = None

    if token:
        headers['Authorization'] = 'Bearer ' + token
    if body is not None:
        headers['Content-Type'] = 'application/json; charset=utf-8'
        data = json.dumps(body, ensure_ascii=False).encode('utf-8')

    request = Request(base + path, data=data, headers=headers, method=method)

    try:
        response = opener.open(request, timeout=10)
    except HTTPError as error:
        response = error

    with response:
        status = response.code
        check(status == expected, 'expected={} actual={}'.format(expected, status))
        result = json.loads(response.read().decode('utf-8-sig'))

    if not quiet:
        passed('{}: expected={} actual={}'.format(label, expected, status))
    return result

def login(label, username, password, role):
    result = call(label, 'POST', '/api/auth/login', body={
        'username': username, 'password': password
    })
    check(result.get('username') == username, 'login username mismatch')
    check(role in result.get('roles', []), 'login role mismatch')

    token = result.get('accessToken', '')
    check(
        result.get('tokenType') == 'Bearer' and
        re.fullmatch(r'[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+', token),
        'missing Bearer JWT'
    )
    return token

def positive_id(value):
    result = value.get('id')
    check(type(result) is int and result > 0, 'missing positive id')
    return result

try:
    parts = urlsplit(base)
    check(
        parts.scheme in ('http', 'https') and parts.hostname and
        not parts.username and not parts.password and
        not parts.query and not parts.fragment,
        'invalid BASE_URL'
    )

    timeout = float(os.environ.get('MESSAGE_TEST_TIMEOUT', '120'))
    check(
        math.isfinite(timeout) and timeout >= 1,
        'timeout must be at least 1 second'
    )

    user_secret = os.environ.pop('MESSAGE_USER_PASSWORD')
    admin_secret = os.environ.pop('MESSAGE_ADMIN_PASSWORD')
    check(user_secret and admin_secret, 'empty password')

    call('GATEWAY_HEALTH', 'GET', '/actuator/health')

    user = login(
        'USER_LOGIN',
        os.environ.get('AUTH_TEST_USERNAME', 'demo-user'),
        user_secret,
        'USER'
    )
    admin = login(
        'ADMIN_LOGIN',
        os.environ.get('AUTH_TEST_ADMIN_USERNAME', 'demo-admin'),
        admin_secret,
        'ADMIN'
    )
    del user_secret, admin_secret

    run = uuid.uuid4().hex[:20]

    seller = positive_id(call(
        'CREATE_SELLER', 'POST', '/api/users', 201, admin,
        {'studentNo': 'mq-s-' + run, 'displayName': 'MQ test seller'}
    ))
    buyer = positive_id(call(
        'CREATE_BUYER', 'POST', '/api/users', 201, admin,
        {'studentNo': 'mq-b-' + run, 'displayName': 'MQ test buyer'}
    ))

    title = 'MQ flow ' + run
    book = positive_id(call(
        'CREATE_BOOK', 'POST', '/api/textbooks', 201, user,
        {
            'title': title,
            'isbn': 'mq-' + run,
            'author': 'MQ test author',
            'publisher': 'MQ test publisher',
            'conditionDescription': 'Almost new',
            'price': 25.50,
            'stock': 3,
            'sellerId': seller
        }
    ))

    payload = {
        'requestId': str(uuid.uuid4()),
        'buyerId': buyer,
        'textbookId': book,
        'quantity': 1
    }
    order = call('CREATE_ORDER', 'POST', '/api/orders', 201, user, payload)
    order_id = positive_id(order)

    def verify_order(value):
        check(
            value['id'] == order_id and
            value['requestId'] == payload['requestId'] and
            value['buyerId'] == buyer and
            value['textbookId'] == book and
            value['sellerId'] == seller and
            value['quantity'] == 1 and
            value['status'] == 'PENDING_PAYMENT' and
            Decimal(str(value['totalAmount'])) == Decimal('25.50'),
            'order fields mismatch'
        )

    verify_order(order)

    print(
        '[INFO] FLOW orderId={} buyerId={} textbookId={}'.format(
            order_id, buyer, book
        ),
        flush=True
    )

    path = '/api/auth/order-notifications?orderId=' + str(order_id)

    def notification():
        rows = call(
            'QUERY_NOTIFICATION', 'GET', path,
            token=admin, quiet=True
        )
        check(
            isinstance(rows, list) and len(rows) <= 1,
            'invalid or duplicate notifications'
        )
        if not rows:
            return None

        row = rows[0]
        uuid.UUID(row['eventId'])

        check(
            row['orderId'] == order_id and
            row['buyerId'] == buyer and
            title in row['content'] and
            row.get('createdAt'),
            'notification fields mismatch'
        )
        return row['eventId']

    deadline = time.monotonic() + timeout
    event_id = notification()

    while event_id is None and time.monotonic() < deadline:
        time.sleep(1)
        event_id = notification()

    check(
        event_id is not None,
        'async notification timed out; inspect producer/consumer logs'
    )
    passed(
        'ASYNC_NOTIFICATION: orderId={} eventId={} count=1'.format(
            order_id, event_id
        )
    )

    verify_order(call(
        'QUERY_ORDER', 'GET',
        '/api/orders/' + str(order_id), token=user
    ))

    repeated = call(
        'RETRY_SAME_REQUEST_ID', 'POST',
        '/api/orders', 201, user, payload
    )
    verify_order(repeated)
    passed('SAME_ORDER: requestId retry returned the original order')

    for _ in range(3):
        time.sleep(1)
        check(
            notification() == event_id,
            'notification changed after requestId retry'
        )

    passed('NOTIFICATION_STABLE: same eventId, count=1 after requestId retry')

    stock = call(
        'QUERY_STOCK', 'GET',
        '/api/textbooks/' + str(book), token=user
    )
    check(stock['id'] == book and stock['stock'] == 2, 'stock should be 2')
    passed('STOCK_DEDUCTED_ONCE: 3 -> 2')

    passed('ALL MESSAGE TESTS PASSED')

except Exception as error:
    # Never print response bodies, credentials, headers or exception URLs.
    detail = str(error) if isinstance(error, AssertionError) else type(error).__name__
    print('[FAIL] {}: {}'.format(step, detail), file=sys.stderr, flush=True)
    sys.exit(1)
PY
