package com.zjgsu.zy.messaging;

import java.math.BigDecimal;
import java.time.Instant;
import java.util.UUID;

public record OrderCreatedEvent(
        String eventId,
        String eventType,
        int schemaVersion,
        String occurredAt,
        String producer,
        Data data) {

    public record Data(
            long orderId,
            String orderNo,
            String requestId,
            long buyerId,
            long sellerId,
            long textbookId,
            String textbookTitle,
            int quantity,
            String totalAmount,
            String currency,
            String status) {}

    public void validate() {
        UUID.fromString(eventId);
        Instant.parse(occurredAt);

        if (!"OrderCreated".equals(eventType)
                || schemaVersion != 1
                || !"order-service".equals(producer)
                || data == null
                || data.orderId() <= 0
                || data.buyerId() <= 0
                || data.sellerId() <= 0
                || data.textbookId() <= 0
                || data.quantity() <= 0
                || data.orderNo() == null
                || data.textbookTitle() == null
                || data.textbookTitle().length() > 120
                || !"CNY".equals(data.currency())
                || !"PENDING_PAYMENT".equals(data.status())) {
            throw new IllegalArgumentException(
                    "INVALID_ORDER_CREATED_EVENT");
        }

        UUID.fromString(data.requestId());

        if (new BigDecimal(data.totalAmount()).signum() <= 0) {
            throw new IllegalArgumentException("INVALID_AMOUNT");
        }
    }
}