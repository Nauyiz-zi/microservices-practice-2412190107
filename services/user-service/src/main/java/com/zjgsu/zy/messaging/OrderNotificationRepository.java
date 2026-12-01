package com.zjgsu.zy.messaging;

import java.util.List;
import org.springframework.data.jpa.repository.JpaRepository;

public interface OrderNotificationRepository
        extends JpaRepository<OrderNotification, String> {

    List<OrderNotification> findByOrderId(Long orderId);
}