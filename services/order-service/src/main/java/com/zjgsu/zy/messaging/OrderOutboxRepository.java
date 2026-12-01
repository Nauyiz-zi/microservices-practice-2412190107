package com.zjgsu.zy.messaging;

import java.time.Instant;
import java.util.List;
import org.springframework.data.jpa.repository.JpaRepository;

public interface OrderOutboxRepository
        extends JpaRepository<OrderOutbox, String> {

    List<OrderOutbox>
    findTop20BySentFalseAndNextAttemptAtLessThanEqualOrderByCreatedAtAsc(
            Instant now);
}