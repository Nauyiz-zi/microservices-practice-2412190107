#!/usr/bin/env bash
# Run baseline, dual, stopped, restored, final in order.
# Requires Docker and Python 3.
set +x
set -Eeuo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

phase="${1:-info}"
case "$phase" in
    baseline|dual|stopped|restored|final|info) ;;
    *) echo '[FAIL] Invalid phase'; exit 1 ;;
esac

PYTHON=''
for candidate in python python3; do
    if command -v "$candidate" >/dev/null 2>&1 &&
       "$candidate" -c 'import sys; assert sys.version_info.major == 3' >/dev/null 2>&1; then
        PYTHON="$candidate"
        break
    fi
done
[[ -n "$PYTHON" ]] || {
    echo '[FAIL] Python 3 is required'
    exit 1
}

password="${AUTH_TEST_ADMIN_PASSWORD-}"
unset AUTH_TEST_ADMIN_PASSWORD
trap 'unset password' EXIT

if [[ "$phase" != info && -z "$password" ]]; then
    IFS= read -r -s \
        -p "Password for ${AUTH_TEST_ADMIN_USERNAME:-demo-admin}: " password
    password=${password%$'\r'}
    printf '\n'
fi

MSYS2_ENV_CONV_EXCL='SCALING_PASSWORD' SCALING_PASSWORD="$password" \
"$PYTHON" - "$phase" <<'PY'
import json, math, os, subprocess, sys, time, uuid
from decimal import Decimal
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import Request, build_opener, ProxyHandler, HTTPRedirectHandler

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None

class TemporaryFailure(Exception):
    pass

def require(value, reason):
    if not value:
        raise AssertionError(reason)

def passed(text):
    print('[PASS] ' + text, flush=True)

def info(text):
    print('[INFO] ' + text, flush=True)

phase = sys.argv[1]
state_file = Path(os.environ.get(
    'SCALING_STATE_FILE', 'work/scaling-test/state.json'))
base = os.environ.get(
    'BASE_URL', 'http://localhost:8080').rstrip('/')
opener = build_opener(ProxyHandler({}), NoRedirect())
token = None
state = {}
step = phase

def save():
    state_file.parent.mkdir(parents=True, exist_ok=True)
    temporary = state_file.with_suffix('.tmp')
    temporary.write_text(
        json.dumps(state, ensure_ascii=False, indent=2),
        encoding='utf-8')
    temporary.replace(state_file)

def command(*args):
    result = subprocess.run(
        ['docker', *args],
        capture_output=True, text=True, encoding='utf-8', errors='replace', timeout=20)
    require(
        result.returncode == 0,
        'Docker command failed; check Docker/Compose')
    return result.stdout

def instances(count):
    end = time.monotonic() + wait_seconds
    while True:
        ids = command(
            'compose', 'ps', '--all', '--quiet',
            'textbook-service').split()
        all_items = (
            json.loads(command('inspect', *ids)) if ids else [])
        running = [
            c for c in all_items if c['State']['Running']]

        if len(running) == count and all(
            c['State'].get('Health', {}).get('Status') == 'healthy'
            for c in running
        ):
            require(
                len({c['Config']['Hostname'] for c in running}) == count,
                'duplicate instance identities')
            return all_items, running

        require(
            time.monotonic() < end,
            'container readiness timed out; expected {} healthy instances'
            .format(count))
        time.sleep(2)

def http(method, path, body=None):
    headers = {
        'Accept': 'application/json',
        'X-Scaling-Run': state.get('run', '-')
    }
    if token:
        headers['Authorization'] = 'Bearer ' + token

    raw = None
    if body is not None:
        raw = json.dumps(body).encode('utf-8')
        headers['Content-Type'] = 'application/json; charset=utf-8'

    try:
        response = opener.open(
            Request(base + path, raw, headers, method=method),
            timeout=30)
    except HTTPError as error:
        response = error
    except (URLError, TimeoutError, OSError) as error:
        reason = getattr(error, 'reason', error)
        kind = type(reason).__name__
        code = getattr(reason, 'winerror', None) or getattr(reason, 'errno', None)
        if method == 'GET' or path == '/api/auth/login':
            raise TemporaryFailure('{} code={}'.format(kind, code))
        raise AssertionError(
            '{} {} transport failed: {} code={}; write not retried automatically'
            .format(method, path, kind, code)) from None

    with response:
        status = response.code

        if (method == 'GET' or path == '/api/auth/login') and status in (500, 502, 503, 504):
            raise TemporaryFailure('HTTP=' + str(status))

        expected = (
            201 if method == 'POST'
            and path != '/api/auth/login' else 200
        )
        require(
            status == expected,
            '{} {} expected={} actual={}'.format(
                method, path, expected, status))
        require(
            response.headers.get('X-Gateway-Service') == 'gateway-service',
            'missing gateway response marker')

        return (
            json.loads(response.read().decode('utf-8-sig')),
            response.headers.get('X-Textbook-Instance')
        )

def verify(value, expected):
    for key in (
        'id', 'title', 'isbn', 'author', 'publisher',
        'conditionDescription', 'stock', 'sellerId', 'listed'
    ):
        require(
            value.get(key) == expected.get(key),
            'record mismatch: ' + key)

    require(
        Decimal(str(value['price'])) == Decimal(str(expected['price'])),
        'record mismatch: price')

def read_record(label, allowed, both=False):
    expected = state['records'][label]
    seen = set()
    end = time.monotonic() + wait_seconds
    retries = 0

    while True:
        try:
            value, host = http(
                'GET', '/api/textbooks/' + str(expected['id']))
            verify(value, expected)

            require(
                host,
                'missing X-Textbook-Instance; rebuild textbook-service first')

            if host not in allowed:
                raise TemporaryFailure(
                    'discovery still points to an unexpected instance')

            if host not in seen:
                info(
                    'READ {} id={} title={} isbn={} price={} stock={} instance={}'
                    .format(
                        label, value['id'], value['title'], value['isbn'],
                        value['price'], value['stock'], host))

            seen.add(host)
            if not both or seen == allowed:
                return seen

        except TemporaryFailure as error:
            retries += 1
            if retries == 1 or retries % 10 == 0:
                info('WAIT {} retry={} reason={}'.format(
                    label, retries, error))

        require(
            time.monotonic() < end,
            'gateway discovery/read timed out; observed='
            + ','.join(sorted(seen)))
        time.sleep(2)

def create_record(label, seller, allowed):
    suffix = state['run'].replace('-', '')[:20]
    body = {
        'title': 'Scaling ' + label + ' ' + suffix,
        'isbn': 's12-' + label + '-' + suffix,
        'author': 'Scaling Test',
        'publisher': 'Scaling Test',
        'conditionDescription': 'Almost new',
        'price': 19.90,
        'stock': 7,
        'sellerId': seller
    }
    value, host = http('POST', '/api/textbooks', body)

    require(
        type(value.get('id')) is int and value['id'] > 0,
        'missing created record id')

    expected = dict(body, id=value['id'], listed=True)
    verify(value, expected)
    state['records'][label] = expected
    save()

    require(
        host in allowed,
        'write handled by unexpected/missing instance')
    info('WRITE {} id={} instance={}'.format(
        label, value['id'], host))

try:
    if phase != 'baseline':
        require(
            state_file.is_file(),
            'run baseline first; state file is missing')
        state = json.loads(
            state_file.read_text(encoding='utf-8'))

    if phase == 'info':
        print(json.dumps(state, ensure_ascii=False, indent=2))
        sys.exit(0)

    url = urlsplit(base)
    require(
        url.scheme in ('http', 'https') and url.hostname
        and not url.username and not url.password
        and not url.query and not url.fragment,
        'invalid BASE_URL')

    wait_seconds = float(os.environ.get(
        'SCALING_WAIT_SECONDS', '180'))
    require(
        math.isfinite(wait_seconds) and 1 <= wait_seconds <= 600,
        'wait must be between 1 and 600 seconds')

    if phase == 'baseline':
        state = {
            'run': str(uuid.uuid4()),
            'base': base,
            'phase': 'baseline-started',
            'records': {}
        }

    require(
        state['base'] == base,
        'use the same BASE_URL in every phase')

    username = os.environ.get(
        'AUTH_TEST_ADMIN_USERNAME', 'demo-admin')
    secret = os.environ.pop('SCALING_PASSWORD')
    require(secret, 'empty password')

    login_deadline = time.monotonic() + wait_seconds
    login_attempt = 0
    while True:
        try:
            login, _ = http(
                'POST', '/api/auth/login',
                {'username': username, 'password': secret})
            break
        except TemporaryFailure as error:
            login_attempt += 1
            require(time.monotonic() < login_deadline,
                    'login service readiness timed out: {}'.format(error))
            info('WAIT_LOGIN retry={} reason={}'.format(login_attempt, error))
            time.sleep(2)
    del secret

    require(
        login.get('username') == username
        and 'ADMIN' in login.get('roles', [])
        and login.get('tokenType') == 'Bearer'
        and login.get('accessToken'),
        'ADMIN login failed')

    token = login['accessToken']
    passed('ADMIN_LOGIN HTTP=200 (token hidden)')

    if phase == 'baseline':
        _, running = instances(1)
        original = running[0]

        state['originalId'] = original['Id']
        state['originalHost'] = original['Config']['Hostname']

        seller, _ = http(
            'POST', '/api/users',
            {
                'studentNo': 'sc12-' + state['run'].replace('-', '')[:20],
                'displayName': 'Scaling seller'
            })
        require(
            type(seller.get('id')) is int and seller['id'] > 0,
            'missing seller id')

        state['sellerId'] = seller['id']
        create_record('A', seller['id'], {state['originalHost']})
        read_record('A', {state['originalHost']})
        passed('BASELINE originalId=' + state['originalId'])

    elif phase in ('dual', 'restored'):
        required_phase = (
            'baseline' if phase == 'dual' else 'stopped')
        require(
            state['phase'] == required_phase,
            'wrong phase; expected previous=' + required_phase)

        _, running = instances(2)
        require(
            state['originalId'] in {c['Id'] for c in running},
            'original container was replaced')

        hosts = {c['Config']['Hostname'] for c in running}

        if phase == 'dual':
            state['dualIds'] = sorted(c['Id'] for c in running)
        else:
            require(
                sorted(c['Id'] for c in running) == state['dualIds'],
                'restoration must reuse original containers')

        read_record('A', hosts, both=True)
        if phase == 'restored':
            read_record('B', hosts)

        passed(
            phase.upper() + ' both instances read record A: '
            + ','.join(sorted(hosts)))

    elif phase == 'stopped':
        require(state['phase'] == 'dual', 'run dual first')

        all_items, running = instances(1)
        original = next(
            (c for c in all_items
             if c['Id'] == state['originalId']), None)

        require(
            original is not None
            and original['State']['Status'] == 'exited',
            'stop the original container; do not remove it')

        survivor = running[0]
        require(
            survivor['Id'] in state['dualIds']
            and survivor['Id'] != state['originalId'],
            'unexpected survivor')

        host = survivor['Config']['Hostname']
        read_record('A', {host})

        if 'B' not in state['records']:
            create_record('B', state['sellerId'], {host})

        require(
            state['records']['A']['id'] != state['records']['B']['id'],
            'A and B must be distinct records')
        read_record('B', {host})

        passed(
            'ORIGINAL_STOPPED originalId={} survivor={}'.format(
                state['originalId'], survivor['Id']))

    elif phase == 'final':
        require(
            state['phase'] == 'restored',
            'verify restored before scaling down')

        _, running = instances(1)
        require(
            running[0]['Id'] in state['dualIds'],
            'unexpected final container')

        host = running[0]['Config']['Hostname']
        read_record('A', {host})
        read_record('B', {host})

        passed(
            'SCALED_DOWN same A/B IDs and fields preserved; instance='
            + host)
        passed('ALL SCALING TESTS PASSED')

    state['phase'] = phase
    save()
    info(
        'run={} recordA={} recordB={} state={}'.format(
            state['run'], state['records']['A']['id'],
            state['records'].get('B', {}).get('id', '-'),
            state_file))

except Exception as error:
    detail = (
        str(error) if isinstance(error, AssertionError)
        else type(error).__name__)
    print(
        '[FAIL] {}: {}'.format(step, detail),
        file=sys.stderr, flush=True)
    sys.exit(1)
PY
