package com.careerready.auth;

import com.careerready.user.Role;
import com.careerready.user.User;
import com.careerready.user.UserRepository;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.security.authentication.AuthenticationManager;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.test.util.ReflectionTestUtils;

import java.security.SecureRandom;
import java.util.Base64;
import java.util.Optional;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.*;

@ExtendWith(MockitoExtension.class)
class AuthServiceTest {

    @Mock
    private UserRepository userRepository;

    @Mock
    private AuthenticationManager authenticationManager;

    private PasswordEncoder passwordEncoder;
    private JwtService jwtService;
    private AuthService authService;

    @BeforeEach
    void setUp() {
        passwordEncoder = new BCryptPasswordEncoder();
        jwtService = new JwtService();
        byte[] keyBytes = new byte[32];
        new SecureRandom().nextBytes(keyBytes);
        ReflectionTestUtils.setField(jwtService, "secretKey", Base64.getEncoder().encodeToString(keyBytes));
        ReflectionTestUtils.setField(jwtService, "jwtExpiration", 3600000L);

        authService = new AuthService(userRepository, passwordEncoder, jwtService, authenticationManager);
    }

    @Test
    void register_ShouldSaveEncodedPasswordAndReturnValidJwt() {
        RegisterRequest request = RegisterRequest.builder()
                .fullName("Jane Doe")
                .email("jane@example.com")
                .password("Password123")
                .build();

        when(userRepository.existsByEmail("jane@example.com")).thenReturn(false);
        when(userRepository.save(any(User.class))).thenAnswer(inv -> {
            User u = inv.getArgument(0);
            u.setId(UUID.randomUUID());
            return u;
        });

        AuthResponse response = authService.register(request);

        assertNotNull(response.getToken());
        assertEquals("jane@example.com", jwtService.extractUsername(response.getToken()));
        assertEquals("jane@example.com", response.getUser().getEmail());
        assertEquals("USER", response.getUser().getRole());
    }

    @Test
    void register_WhenEmailExists_ShouldThrowRuntimeException() {
        RegisterRequest request = RegisterRequest.builder()
                .fullName("Jane Doe")
                .email("jane@example.com")
                .password("Password123")
                .build();

        when(userRepository.existsByEmail("jane@example.com")).thenReturn(true);

        RuntimeException ex = assertThrows(RuntimeException.class, () -> authService.register(request));
        assertEquals("Email already exists", ex.getMessage());
        verify(userRepository, never()).save(any());
    }

    @Test
    void login_ShouldAuthenticateAndReturnValidJwt() {
        User existing = User.builder()
                .id(UUID.randomUUID())
                .fullName("Jane Doe")
                .email("jane@example.com")
                .password(passwordEncoder.encode("Password123"))
                .role(Role.USER)
                .build();

        LoginRequest request = LoginRequest.builder()
                .email("jane@example.com")
                .password("Password123")
                .build();

        when(userRepository.findByEmail("jane@example.com")).thenReturn(Optional.of(existing));

        AuthResponse response = authService.login(request);

        verify(authenticationManager).authenticate(
                new UsernamePasswordAuthenticationToken("jane@example.com", "Password123")
        );
        assertNotNull(response.getToken());
        assertTrue(jwtService.isTokenValid(response.getToken(), existing));
    }
}
