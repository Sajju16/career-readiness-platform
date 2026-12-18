package com.careerready.resume;

import lombok.RequiredArgsConstructor;
import org.springframework.context.annotation.Profile;
import org.springframework.http.CacheControl;
import org.springframework.http.ContentDisposition;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.io.IOException;
import java.nio.file.NoSuchFileException;
import java.util.Map;

/**
 * Serves locally stored resume PDFs in the {@code local} profile only when
 * accompanied by a valid, unexpired HMAC signature.
 */
@RestController
@Profile("local")
@RequestMapping("/api/resumes/files")
@RequiredArgsConstructor
public class LocalResumeFileController {

    private final LocalStorageService localStorageService;

    @GetMapping("/{fileName}")
    public ResponseEntity<?> downloadSignedResume(
            @PathVariable String fileName,
            @RequestParam(name = "expires", required = false) Long expires,
            @RequestParam(name = "signature", required = false) String signature) {
        try {
            byte[] content = localStorageService.loadSignedFile(fileName, expires, signature);
            HttpHeaders headers = new HttpHeaders();
            headers.setContentType(MediaType.APPLICATION_PDF);
            headers.setContentDisposition(ContentDisposition.inline().filename(fileName).build());
            headers.set("X-Content-Type-Options", "nosniff");
            headers.setCacheControl(CacheControl.noStore());
            return new ResponseEntity<>(content, headers, HttpStatus.OK);
        } catch (SecurityException e) {
            return ResponseEntity.status(HttpStatus.FORBIDDEN).body(Map.of("error", e.getMessage()));
        } catch (IllegalArgumentException e) {
            return ResponseEntity.badRequest().body(Map.of("error", e.getMessage()));
        } catch (NoSuchFileException e) {
            return ResponseEntity.status(HttpStatus.NOT_FOUND).body(Map.of("error", "Resume file not found"));
        } catch (IOException e) {
            return ResponseEntity.status(HttpStatus.INTERNAL_SERVER_ERROR)
                    .body(Map.of("error", "Failed to read resume file"));
        }
    }
}
