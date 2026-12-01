package com.zjgsu.zy.service;

import com.zjgsu.zy.client.TextbookClient;
import com.zjgsu.zy.dto.OrderDtos;
import com.zjgsu.zy.model.TradeOrder;
import com.zjgsu.zy.repository.OrderRepository;
import java.math.BigDecimal;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import java.time.Instant;
import java.util.UUID;
import com.zjgsu.zy.messaging.*;
import tools.jackson.databind.ObjectMapper;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

@Service
public class OrderWriter {
    private final OrderRepository orders;
    private final OrderOutboxRepository outbox;
    private final ObjectMapper json;
    private final TransactionTemplate transaction;

    public OrderWriter(
            OrderRepository orders,
            OrderOutboxRepository outbox,
            ObjectMapper json,
            PlatformTransactionManager manager) {
        this.orders = orders;
        this.outbox = outbox;
        this.json = json;
        this.transaction = new TransactionTemplate(manager);
    }

    public TradeOrder save(OrderDtos.Create request, String requestId,
                           TextbookClient.Deduction result) {
        TradeOrder order = new TradeOrder();
        order.requestId = requestId;
        order.orderNo = result.orderNo();
        order.buyerId = request.buyerId();
        order.sellerId = result.sellerId();
        order.textbookId = result.textbookId();
        order.textbookTitle = result.textbookTitle();
        order.quantity = result.quantity();
        order.unitPrice = result.unitPrice();
        order.totalAmount = result.unitPrice().multiply(BigDecimal.valueOf(result.quantity()));
        order.status = "PENDING_PAYMENT";

        // 远程调用已经结束；本地事务只保存订单和Outbox。
        try {
            return transaction.execute(tx -> {
                var saved = orders.saveAndFlush(order);
                var now = Instant.now();

                var event = new OrderCreatedEvent(
                        UUID.randomUUID().toString(),
                        "OrderCreated",
                        1,
                        now.toString(),
                        "order-service",
                        new OrderCreatedEvent.Data(
                                saved.id,
                                saved.orderNo,
                                saved.requestId,
                                saved.buyerId,
                                saved.sellerId,
                                saved.textbookId,
                                saved.textbookTitle,
                                saved.quantity,
                                saved.totalAmount.toPlainString(),
                                "CNY",
                                saved.status));

                event.validate();

                var row = new OrderOutbox();
                row.eventId = event.eventId();
                row.orderId = saved.id;
                row.payload = json.writeValueAsString(event);
                row.createdAt = now;
                row.nextAttemptAt = now;

                outbox.saveAndFlush(row);
                return saved;
            });
        } catch (DataIntegrityViolationException ex) {
            var existing = orders.findByRequestId(requestId);
            if (existing.isPresent()) {
                requireSame(existing.get(), request);
                return existing.get();
            }
            throw new ApiException(HttpStatus.CONFLICT, "ORDER_PERSIST_FAILED",
                    "订单数据写入冲突，请保留原requestId，不要生成新编号重试");
        }
    }

    public void requireSame(TradeOrder existing, OrderDtos.Create request) {
        if (!existing.buyerId.equals(request.buyerId())
                || !existing.textbookId.equals(request.textbookId())
                || !existing.quantity.equals(request.quantity())) {
            throw new ApiException(HttpStatus.CONFLICT, "IDEMPOTENCY_CONFLICT",
                    "同一requestId不能对应不同的买家、教材或数量");
        }
    }
}

