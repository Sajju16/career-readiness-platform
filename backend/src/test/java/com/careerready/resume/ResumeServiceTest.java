package com.careerready.resume;

import com.careerready.resume.dto.ResumeResponse;
import com.careerready.user.Role;
import com.careerready.user.User;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.InjectMocks;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.mock.web.MockMultipartFile;

import java.nio.charset.StandardCharsets;
import java.util.Optional;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.*;

@ExtendWith(MockitoExtension.class)
class ResumeServiceTest {

    @Mock
    private ResumeRepository resumeRepository;

    @Mock
    private StorageService storageService;

    @InjectMocks
    private ResumeService resumeService;

    private User user;

    @BeforeEach
    void setUp() {
        user = User.builder()
                .id(UUID.randomUUID())
                .fullName("Test Student")
                .email("student@example.com")
                .password("encoded")
                .role(Role.USER)
                .build();
    }

    @Test
    void uploadResume_WhenExistingResumeExists_ShouldReplaceAndDeleteOldFile() throws Exception {
        Resume existing = Resume.builder()
                .id(UUID.randomUUID())
                .user(user)
                .fileName("old.pdf")
                .fileUrl("old_file.pdf")
                .fileSize(100L)
                .mimeType("application/pdf")
                .build();

        MockMultipartFile newFile = new MockMultipartFile(
                "file",
                "new_resume.pdf",
                "application/pdf",
                "%PDF-1.4\nNew".getBytes(StandardCharsets.UTF_8)
        );

        when(resumeRepository.findByUserId(user.getId())).thenReturn(Optional.of(existing));
        when(storageService.uploadFile(anyString(), eq(newFile))).thenReturn("new_stored.pdf");
        when(resumeRepository.save(any(Resume.class))).thenAnswer(inv -> inv.getArgument(0));
        when(storageService.generateSignedUrl("new_stored.pdf"))
                .thenReturn("http://127.0.0.1:8080/api/resumes/files/new_stored.pdf?expires=123&signature=abc");

        ResumeResponse response = resumeService.uploadResume(user, newFile);

        assertEquals("new_resume.pdf", response.getFileName());
        assertTrue(response.getFileUrl().contains("new_stored.pdf"));
        verify(storageService).deleteFile("old_file.pdf");
        verify(storageService).uploadFile(anyString(), eq(newFile));
    }

    @Test
    void deleteResume_ShouldDeleteFromStorageAndRepository() {
        Resume existing = Resume.builder()
                .id(UUID.randomUUID())
                .user(user)
                .fileName("cv.pdf")
                .fileUrl("stored_cv.pdf")
                .fileSize(100L)
                .mimeType("application/pdf")
                .build();

        when(resumeRepository.findByUserId(user.getId())).thenReturn(Optional.of(existing));

        resumeService.deleteResume(user);

        verify(storageService).deleteFile("stored_cv.pdf");
        verify(resumeRepository).delete(existing);
    }
}
