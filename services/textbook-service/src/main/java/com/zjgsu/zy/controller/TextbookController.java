package com.zjgsu.zy.controller;

import com.zjgsu.zy.dto.TextbookDtos;
import com.zjgsu.zy.service.TextbookService;
import jakarta.validation.Valid;
import java.util.List;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

@RestController
@RequestMapping("/api/textbooks")
public class TextbookController {
    private static final Logger log =
            LoggerFactory.getLogger(TextbookController.class);

    private final String instance =
            System.getenv().getOrDefault("HOSTNAME", "local");

    private final TextbookService service;

    public TextbookController(TextbookService service) {
        this.service = service;
    }

    private void record(String method, Long id, String run) {
        String safeRun =
                run != null && run.matches("[A-Fa-f0-9-]{36}") ? run : "-";

        log.info(
                "SCALING_REQUEST instance={} method={} textbookId={} run={}",
                instance, method, id, safeRun);
    }

    @PostMapping
    public ResponseEntity<TextbookDtos.View> create(
            @Valid @RequestBody TextbookDtos.Create request,
            @RequestHeader(
                    value = "X-Scaling-Run",
                    required = false) String run) {

        var result = service.create(request);
        record("POST", result.id(), run);

        return ResponseEntity.status(201)
                .header("X-Textbook-Instance", instance)
                .body(result);
    }

    @GetMapping
    public List<TextbookDtos.View> list(
            @RequestParam(defaultValue = "") String keyword) {
        return service.list(keyword);
    }

    @GetMapping("/{id}")
    public ResponseEntity<TextbookDtos.View> get(
            @PathVariable Long id,
            @RequestHeader(
                    value = "X-Scaling-Run",
                    required = false) String run) {

        var result = service.get(id);
        record("GET", result.id(), run);

        return ResponseEntity.ok()
                .header("X-Textbook-Instance", instance)
                .body(result);
    }
}