package com.careerready.resume;

import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Profile;
import org.springframework.stereotype.Service;
import org.springframework.web.multipart.MultipartFile;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.Instant;
import java.util.Base64;
import java.util.regex.Pattern;

/**
 * Local filesystem implementation of {@link StorageService} for offline execution.
 * Stores PDFs outside static web assets and issues short-lived HMAC-SHA256 signed download URLs.
 */
@Slf4j
@Service
@Profile("local")
public class LocalStorageService implements StorageService {

    private static final String HMAC_ALGORITHM = "HmacSHA256";
    private static final Pattern SAFE_PDF_FILENAME = Pattern.compile("^[a-zA-Z0-9._-]+\\.[pP][dD][fF]$");

    private final Path rootDirectory;
    private final String baseUrl;
    private final long signedUrlTtlSeconds;
    private final byte[] signingKeyBytes;

    public LocalStorageService(
            @Value("${app.storage.local-dir:./local-storage/resumes}") String localDir,
            @Value("${app.storage.local.base-url:http://127.0.0.1:8080}") String baseUrl,
            @Value("${app.storage.local.signed-url-ttl-seconds:300}") long signedUrlTtlSeconds,
            @Value("${app.storage.local.signing-secret:}") String signingSecret
    ) throws IOException {
        if (signedUrlTtlSeconds <= 0) {
            throw new IllegalArgumentException("Signed URL TTL must be positive");
        }
        this.rootDirectory = Paths.get(localDir).toAbsolutePath().normalize();
        Files.createDirectories(this.rootDirectory);
        this.baseUrl = baseUrl.replaceAll("/+$", "");
        this.signedUrlTtlSeconds = signedUrlTtlSeconds;
        this.signingKeyBytes = deriveSigningKey(signingSecret);
    }

    @Override
    public String uploadFile(String fileName, MultipartFile file) throws IOException {
        if (file == null || file.isEmpty()) {
            throw new IllegalArgumentException("File is empty");
        }
        String safeFileName = sanitizeFileName(fileName, false);
        Path target = resolveSafePath(safeFileName);
        Files.copy(file.getInputStream(), target, StandardCopyOption.REPLACE_EXISTING);
        log.debug("Stored resume locally at {}", target);
        return safeFileName;
    }

    @Override
    public String generateSignedUrl(String fileName) {
        String safeFileName = sanitizeFileName(fileName, true);
        long expiresAt = Instant.now().getEpochSecond() + signedUrlTtlSeconds;
        String signature = sign(safeFileName, expiresAt);
        return String.format("%s/api/resumes/files/%s?expires=%d&signature=%s",
                baseUrl, safeFileName, expiresAt, signature);
    }

    @Override
    public void deleteFile(String fileName) {
        try {
            String safeFileName = sanitizeFileName(fileName, true);
            Path target = resolveSafePath(safeFileName);
            Files.deleteIfExists(target);
        } catch (Exception e) {
            log.warn("Failed to delete local resume file: {}", e.getMessage());
        }
    }

    /**
     * Validates signed URL parameters and path safety before returning PDF bytes.
     */
    public byte[] loadSignedFile(String fileName, Long expiresAt, String signature) throws IOException {
        if (expiresAt == null || signature == null || signature.isBlank()) {
            throw new SecurityException("Missing signed URL parameters");
        }
        String safeFileName = sanitizeFileName(fileName, false);

        if (Instant.now().getEpochSecond() > expiresAt) {
            throw new SecurityException("Signed URL has expired");
        }

        String expectedSignature = sign(safeFileName, expiresAt);
        byte[] expectedBytes = expectedSignature.getBytes(StandardCharsets.UTF_8);
        byte[] providedBytes = signature.getBytes(StandardCharsets.UTF_8);
        if (!MessageDigest.isEqual(expectedBytes, providedBytes)) {
            throw new SecurityException("Invalid signed URL signature");
        }

        Path target = resolveSafePath(safeFileName);
        if (!Files.isRegularFile(target)) {
            throw new NoSuchFileException("Resume file not found");
        }

        return Files.readAllBytes(target);
    }

    Path getRootDirectory() {
        return rootDirectory;
    }

    private String sanitizeFileName(String rawFileName, boolean allowHttpUrlPrefix) {
        if (rawFileName == null || rawFileName.isBlank()) {
            throw new IllegalArgumentException("File name cannot be empty");
        }
        String candidate = rawFileName.trim();
        if (allowHttpUrlPrefix && (candidate.startsWith("http://") || candidate.startsWith("https://"))) {
            int queryIndex = candidate.indexOf('?');
            if (queryIndex >= 0) {
                candidate = candidate.substring(0, queryIndex);
            }
            int lastSlash = candidate.lastIndexOf('/');
            if (lastSlash >= 0) {
                candidate = candidate.substring(lastSlash + 1);
            }
        }

        if (candidate.contains("\0") || candidate.contains("..") || candidate.contains("/") || candidate.contains("\\")) {
            throw new SecurityException("Invalid file name or path traversal attempt");
        }
        if (candidate.startsWith(".") || !SAFE_PDF_FILENAME.matcher(candidate).matches()) {
            throw new IllegalArgumentException("Invalid resume file name");
        }
        return candidate;
    }

    private Path resolveSafePath(String safeFileName) {
        Path resolved = rootDirectory.resolve(safeFileName).normalize();
        if (!resolved.startsWith(rootDirectory) || !rootDirectory.equals(resolved.getParent())) {
            throw new SecurityException("Resolved path escapes storage directory");
        }
        return resolved;
    }

    private String sign(String safeFileName, long expiresAt) {
        try {
            Mac mac = Mac.getInstance(HMAC_ALGORITHM);
            mac.init(new SecretKeySpec(signingKeyBytes, HMAC_ALGORITHM));
            byte[] payload = (safeFileName + ":" + expiresAt).getBytes(StandardCharsets.UTF_8);
            return Base64.getUrlEncoder().withoutPadding().encodeToString(mac.doFinal(payload));
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException("Failed to sign local resume URL", e);
        }
    }

    private static byte[] deriveSigningKey(String signingSecret) {
        if (signingSecret != null && !signingSecret.isBlank()) {
            try {
                return MessageDigest.getInstance("SHA-256")
                        .digest(signingSecret.trim().getBytes(StandardCharsets.UTF_8));
            } catch (GeneralSecurityException e) {
                throw new IllegalStateException("SHA-256 algorithm unavailable", e);
            }
        }
        byte[] generated = new byte[32];
        new SecureRandom().nextBytes(generated);
        return generated;
    }
}
