package com.zjgsu.zy.auth;

import java.io.Console;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.nio.CharBuffer;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Base64;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;

public class PasswordHashTool {
    public static void main(String[] args) {
        try {
            generate(args);
        } catch (Exception ex) {
            System.err.println("[FAIL] " + ex.getMessage());
            System.exit(1);
        }
    }

    private static void generate(String[] args) throws Exception {
        char[] password = null;
        char[] confirm = null;
        try {
            if (args.length == 1 && "--stdin-base64".equals(args[0])) {
                var input = new BufferedReader(new InputStreamReader(
                        System.in, StandardCharsets.US_ASCII));
                password = readEncoded(input);
                confirm = readEncoded(input);
            } else if (args.length == 0) {
                Console console = System.console();
                if (console == null) {
                    throw new IllegalStateException(
                            "No Java console; use PowerShell secure input with --stdin-base64");
                }
                password = console.readPassword("Password (12+ characters): ");
                if (password == null) {
                    throw new IllegalArgumentException("Password input was cancelled");
                }
                confirm = console.readPassword("Confirm password: ");
            } else {
                throw new IllegalArgumentException("Usage: PasswordHashTool [--stdin-base64]");
            }
            if (password == null || confirm == null) {
                throw new IllegalArgumentException("Password input was cancelled");
            }
            int bytes = StandardCharsets.UTF_8.encode(CharBuffer.wrap(password)).remaining();
            if (password.length < 12 || bytes > 72
                    || !Arrays.equals(password, confirm)) {
                throw new IllegalArgumentException("密码至少12字符、最多72字节，两次输入一致");
            }
            System.out.println("BCrypt hash (cost=12):");
            System.out.println(new BCryptPasswordEncoder(12).encode(CharBuffer.wrap(password)));
        } finally {
            if (password != null) Arrays.fill(password, '\0');
            if (confirm != null) Arrays.fill(confirm, '\0');
        }
    }

    private static char[] readEncoded(BufferedReader input) throws Exception {
        String line = input.readLine();
        if (line == null || line.length() > 96) {
            throw new IllegalArgumentException("Missing input or password exceeds 72 UTF-8 bytes");
        }
        byte[] bytes = Base64.getDecoder().decode(line);
        try {
            CharBuffer decoded = StandardCharsets.UTF_8.decode(java.nio.ByteBuffer.wrap(bytes));
            char[] result = new char[decoded.remaining()];
            decoded.get(result);
            if (decoded.hasArray()) Arrays.fill(decoded.array(), '\0');
            return result;
        } finally {
            Arrays.fill(bytes, (byte) 0);
        }
    }
}
