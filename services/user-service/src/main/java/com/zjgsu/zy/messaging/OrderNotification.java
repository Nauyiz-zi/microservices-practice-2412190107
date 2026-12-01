package com.zjgsu.zy.messaging;

import jakarta.persistence.*;
import java.time.Instant;

@Entity
@Table(name = "order_notifications")
public class OrderNotification {
    @Id
    @Column(length = 36)
    public String eventId;

    @Column(nullable = false, unique = true)
    public Long orderId;

    @Column(nullable = false)
    public Long buyerId;

    @Column(nullable = false, length = 1000)
    public String content;

    @Column(nullable = false)
    public Instant createdAt;

    @Version
    public Long version;
}