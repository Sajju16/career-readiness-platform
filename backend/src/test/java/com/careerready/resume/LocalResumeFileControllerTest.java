package com.careerready.resume;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.springframework.http.MediaType;
import org.springframework.mock.web.MockMultipartFile;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;

import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

class LocalResumeFileControllerTest {

    @TempDir
    Path tempDir;

    private LocalStorageService localStorageService;
    private MockMvc mockMvc;

    @BeforeEach
    void setUp() throws Exception {
        localStorageService = new LocalStorageService(
                tempDir.toString(),
                "http://127.0.0.1:8080",
                300,
                ""
        );
        LocalResumeFileController controller = new LocalResumeFileController(localStorageService);
        mockMvc = MockMvcBuilders.standaloneSetup(controller).build();
    }

    @Test
    void downloadSignedResume_WithValidSignature_ShouldReturnPdfAndSecurityHeaders() throws Exception {
        byte[] pdfBytes = "%PDF-1.4\nResume Body".getBytes(StandardCharsets.UTF_8);
        MockMultipartFile file = new MockMultipartFile("file", "cv.pdf", "application/pdf", pdfBytes);
        String storedName = localStorageService.uploadFile("u1_1000.pdf", file);
        URI signedUri = URI.create(localStorageService.generateSignedUrl(storedName));

        mockMvc.perform(get(signedUri.getPath() + "?" + signedUri.getQuery()))
                .andExpect(status().isOk())
                .andExpect(content().contentType(MediaType.APPLICATION_PDF))
                .andExpect(header().string("X-Content-Type-Options", "nosniff"))
                .andExpect(header().string("Cache-Control", "no-store"))
                .andExpect(content().bytes(pdfBytes));
    }

    @Test
    void downloadSignedResume_WithoutSignature_ShouldReturnForbidden() throws Exception {
        mockMvc.perform(get("/api/resumes/files/u1_1000.pdf"))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.error").exists());
    }

    @Test
    void downloadSignedResume_WithInvalidSignature_ShouldReturnForbidden() throws Exception {
        byte[] pdfBytes = "%PDF-1.4\nResume Body".getBytes(StandardCharsets.UTF_8);
        MockMultipartFile file = new MockMultipartFile("file", "cv.pdf", "application/pdf", pdfBytes);
        localStorageService.uploadFile("u1_1000.pdf", file);

        mockMvc.perform(get("/api/resumes/files/u1_1000.pdf?expires=9999999999&signature=invalid"))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.error").value("Invalid signed URL signature"));
    }

    @Test
    void downloadSignedResume_WhenFileDeleted_ShouldReturnNotFound() throws Exception {
        byte[] pdfBytes = "%PDF-1.4\nResume Body".getBytes(StandardCharsets.UTF_8);
        MockMultipartFile file = new MockMultipartFile("file", "cv.pdf", "application/pdf", pdfBytes);
        String storedName = localStorageService.uploadFile("u1_1000.pdf", file);
        URI signedUri = URI.create(localStorageService.generateSignedUrl(storedName));
        localStorageService.deleteFile(storedName);

        mockMvc.perform(get(signedUri.getPath() + "?" + signedUri.getQuery()))
                .andExpect(status().isNotFound())
                .andExpect(jsonPath("$.error").value("Resume file not found"));
    }
}
