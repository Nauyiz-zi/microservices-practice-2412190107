package com.zjgsu.zy.messaging;

import java.time.Instant;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

@Service
public class OrderNotificationWriter {
    private final OrderNotificationRepository notifications;

    public OrderNotificationWriter(
            OrderNotificationRepository notifications) {
        this.notifications = notifications;
    }

    public boolean isDuplicate(OrderCreatedEvent event) {
        return notifications.findById(event.eventId())
                .map(n -> n.orderId == event.data().orderId()
                        && n.buyerId == event.data().buyerId())
                .orElse(false);
    }

    @Transactional
    public boolean accept(OrderCreatedEvent event) {
        if (notifications.existsById(event.eventId())) {
            if (isDuplicate(event)) {
                return false;
            }
            throw new IllegalArgumentException("EVENT_ID_CONFLICT");
        }

        var data = event.data();
        var row = new OrderNotification();

        row.eventId = event.eventId();
        row.orderId = data.orderId();
        row.buyerId = data.buyerId();
        row.content = "订单已创建：" + data.textbookTitle()
                + "，数量" + data.quantity()
                + "，金额" + data.totalAmount()
                + "元，等待付款。";
        row.createdAt = Instant.now();

        notifications.saveAndFlush(row);
        return true;
    }
}