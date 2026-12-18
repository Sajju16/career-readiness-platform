package com.careerready.resume;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.springframework.mock.web.MockMultipartFile;

import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.time.Instant;
import java.util.Arrays;
import java.util.Map;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.*;

class LocalStorageServiceTest {

    @TempDir
    Path tempDir;

    private LocalStorageService storageService;

    @BeforeEach
    void setUp() throws Exception {
        storageService = new LocalStorageService(
                tempDir.toString(),
                "http://127.0.0.1:8080",
                300,
                ""
        );
    }

    @Test
    void uploadGenerateSignedUrlLoadAndDelete_ShouldSucceed() throws Exception {
        byte[] pdfBytes = "%PDF-1.4\nSample Resume Content".getBytes(StandardCharsets.UTF_8);
        MockMultipartFile file = new MockMultipartFile(
                "file",
                "resume.pdf",
                "application/pdf",
                pdfBytes
        );

        String storedName = storageService.uploadFile("user1_12345.pdf", file);
        assertEquals("user1_12345.pdf", storedName);
        assertTrue(Files.exists(tempDir.resolve(storedName)));

        String signedUrl = storageService.generateSignedUrl(storedName);
        URI uri = URI.create(signedUrl);
        assertEquals("http", uri.getScheme());
        assertEquals("127.0.0.1", uri.getHost());
        assertEquals(8080, uri.getPort());
        assertEquals("/api/resumes/files/user1_12345.pdf", uri.getPath());

        Map<String, String> query = parseQuery(uri.getQuery());
        long expires = Long.parseLong(query.get("expires"));
        String signature = query.get("signature");

        byte[] loaded = storageService.loadSignedFile(storedName, expires, signature);
        assertArrayEquals(pdfBytes, loaded);

        storageService.deleteFile(storedName);
        assertFalse(Files.exists(tempDir.resolve(storedName)));
        assertThrows(NoSuchFileException.class, () -> storageService.loadSignedFile(storedName, expires, signature));
    }

    @Test
    void loadSignedFile_ShouldRejectTamperedExpiredOrMissingSignature() throws Exception {
        byte[] pdfBytes = "%PDF-1.4\nContent".getBytes(StandardCharsets.UTF_8);
        MockMultipartFile file = new MockMultipartFile("file", "resume.pdf", "application/pdf", pdfBytes);
        storageService.uploadFile("user2_12345.pdf", file);

        String signedUrl = storageService.generateSignedUrl("user2_12345.pdf");
        Map<String, String> query = parseQuery(URI.create(signedUrl).getQuery());
        long expires = Long.parseLong(query.get("expires"));
        String signature = query.get("signature");

        assertThrows(SecurityException.class, () ->
                storageService.loadSignedFile("user2_12345.pdf", expires, signature + "tampered"));
        assertThrows(SecurityException.class, () ->
                storageService.loadSignedFile("user2_12345.pdf", expires + 1, signature));
        assertThrows(SecurityException.class, () ->
                storageService.loadSignedFile("other_12345.pdf", expires, signature));
        assertThrows(SecurityException.class, () ->
                storageService.loadSignedFile("user2_12345.pdf", null, signature));
        assertThrows(SecurityException.class, () ->
                storageService.loadSignedFile("user2_12345.pdf", expires, ""));

        LocalStorageService shortLivedService = new LocalStorageService(
                tempDir.toString(),
                "http://127.0.0.1:8080",
                1,
                "test-signing-key"
        );
        long pastExpiry = Instant.now().getEpochSecond() - 10;
        assertThrows(SecurityException.class, () ->
                shortLivedService.loadSignedFile("user2_12345.pdf", pastExpiry, "any"));
    }

    @Test
    void storageOperations_ShouldPreventPathTraversal() {
        MockMultipartFile file = new MockMultipartFile(
                "file",
                "resume.pdf",
                "application/pdf",
                "%PDF-1.4".getBytes(StandardCharsets.UTF_8)
        );

        assertThrows(SecurityException.class, () -> storageService.uploadFile("../escape.pdf", file));
        assertThrows(SecurityException.class, () -> storageService.uploadFile("sub/escape.pdf", file));
        assertThrows(SecurityException.class, () -> storageService.uploadFile("sub\\escape.pdf", file));
        assertThrows(IllegalArgumentException.class, () -> storageService.uploadFile("not_a_pdf.txt", file));

        long future = Instant.now().getEpochSecond() + 60;
        assertThrows(SecurityException.class, () -> storageService.loadSignedFile("../escape.pdf", future, "sig"));
        assertThrows(SecurityException.class, () -> storageService.loadSignedFile("dir/escape.pdf", future, "sig"));
    }

    private static Map<String, String> parseQuery(String query) {
        return Arrays.stream(query.split("&"))
                .map(part -> part.split("=", 2))
                .collect(Collectors.toMap(kv -> kv[0], kv -> kv[1]));
    }
}
