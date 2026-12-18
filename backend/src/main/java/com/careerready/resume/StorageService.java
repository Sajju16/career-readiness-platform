package com.careerready.resume;

import org.springframework.web.multipart.MultipartFile;

import java.io.IOException;

/**
 * Storage abstraction for uploading, signing, and deleting user resume files.
 */
public interface StorageService {

    String uploadFile(String fileName, MultipartFile file) throws IOException;

    String generateSignedUrl(String fileName);

    void deleteFile(String fileName);
}
