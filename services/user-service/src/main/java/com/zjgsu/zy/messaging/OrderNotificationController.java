package com.zjgsu.zy.messaging;

import java.time.Instant;
import java.util.List;
import org.springframework.web.bind.annotation.*;

@RestController
public class OrderNotificationController {
    private final OrderNotificationRepository notifications;

    public OrderNotificationController(
            OrderNotificationRepository notifications) {
        this.notifications = notifications;
    }

    public record View(
            String eventId,
            Long orderId,
            Long buyerId,
            String content,
            Instant createdAt) {}

    @GetMapping("/api/auth/order-notifications")
    public List<View> list(@RequestParam Long orderId) {
        return notifications.findByOrderId(orderId).stream()
                .map(n -> new View(
                        n.eventId, n.orderId, n.buyerId,
                        n.content, n.createdAt))
                .toList();
    }
}