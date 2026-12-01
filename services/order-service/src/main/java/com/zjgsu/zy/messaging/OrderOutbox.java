package com.zjgsu.zy.messaging;

import jakarta.persistence.*;
import java.time.Instant;

@Entity
@Table(name = "order_event_outbox")
public class OrderOutbox {
    @Id
    @Column(length = 36)
    public String eventId;

    @Column(nullable = false, unique = true)
    public Long orderId;

    @Lob
    @Column(nullable = false, columnDefinition = "TEXT")
    public String payload;

    @Column(nullable = false)
    public boolean sent;

    @Column(nullable = false)
    public int attempts;

    @Column(nullable = false)
    public Instant createdAt;

    @Column(nullable = false)
    public Instant nextAttemptAt;

    @Version
    public Long version;
}