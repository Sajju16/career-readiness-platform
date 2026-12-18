package com.careerready.config;

import org.junit.jupiter.api.Test;
import org.springframework.boot.env.YamlPropertySourceLoader;
import org.springframework.core.env.PropertySource;
import org.springframework.core.io.ClassPathResource;

import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

class LocalProfileConfigurationTest {

    @Test
    void applicationLocalYml_ShouldContainIsolatedLocalConfiguration() throws Exception {
        YamlPropertySourceLoader loader = new YamlPropertySourceLoader();
        List<PropertySource<?>> sources = loader.load("local", new ClassPathResource("application-local.yml"));
        assertFalse(sources.isEmpty());
        PropertySource<?> props = sources.get(0);

        assertEquals("127.0.0.1", props.getProperty("server.address"));
        assertEquals("${LOCAL_PORT:8080}", props.getProperty("server.port"));
        assertEquals("${LOCAL_DB_URL:jdbc:postgresql://127.0.0.1:5434/career_ready}", props.getProperty("spring.datasource.url"));
        assertEquals("${LOCAL_DB_USERNAME:career_user}", props.getProperty("spring.datasource.username"));
        assertEquals("${LOCAL_DB_PASSWORD}", props.getProperty("spring.datasource.password"));
        assertEquals("classpath:db/migration-local", props.getProperty("spring.flyway.locations"));
        assertEquals("validate", props.getProperty("spring.jpa.hibernate.ddl-auto"));
        assertEquals("${LOCAL_AI_SERVICE_URL:http://127.0.0.1:8000}", props.getProperty("ai.service.base-url"));
        assertEquals("${LOCAL_FRONTEND_URL:http://localhost:5173}", props.getProperty("cors.allowed-origins"));
        assertEquals("${LOCAL_JWT_SECRET}", props.getProperty("jwt.secret"));
        assertEquals("", props.getProperty("supabase.url"));
        assertEquals("", props.getProperty("supabase.key"));
    }

    @Test
    void localFlywayMigrations_ShouldIncludeCoreMigrationsAndExcludeSupabaseStoragePolicies() {
        assertTrue(new ClassPathResource("db/migration-local/V1__create_users_table.sql").exists());
        assertTrue(new ClassPathResource("db/migration-local/V2__create_career_goals_table.sql").exists());
        assertTrue(new ClassPathResource("db/migration-local/V3__create_resumes_table.sql").exists());
        assertFalse(new ClassPathResource("db/migration-local/V4__add_storage_rls_policy.sql").exists());
        assertFalse(new ClassPathResource("db/migration-local/V5__add_storage_rls_select_policy.sql").exists());
        assertTrue(new ClassPathResource("db/migration-local/V6__create_resume_analyses_table.sql").exists());
        assertTrue(new ClassPathResource("db/migration-local/V7__add_m6_columns_to_resume_analyses.sql").exists());
        assertTrue(new ClassPathResource("db/migration-local/V8__add_roadmap_to_resume_analyses.sql").exists());
    }
}
