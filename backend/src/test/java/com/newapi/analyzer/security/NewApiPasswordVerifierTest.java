package com.newapi.analyzer.security;

import org.bouncycastle.crypto.generators.Argon2BytesGenerator;
import org.bouncycastle.crypto.params.Argon2Parameters;
import org.bouncycastle.util.encoders.Hex;
import org.junit.jupiter.api.Test;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Base64;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * 校验 NewApiPasswordVerifier 同时兼容 new-api 升级前（bcrypt）与升级后（Argon2id）的密码格式。
 */
class NewApiPasswordVerifierTest {

    private final BCryptPasswordEncoder bcrypt = new BCryptPasswordEncoder();
    private final NewApiPasswordVerifier verifier = new NewApiPasswordVerifier();

    private static byte[] salt(int seed) {
        byte[] salt = new byte[16];
        for (int i = 0; i < salt.length; i++) {
            salt[i] = (byte) (seed * 31 + i);
        }
        return salt;
    }

    // ---- Argon2id（new-api v1.0.0-rc.34 起）----

    @Test
    void argon2EncodingMatchesRfc9106Vector() {
        // RFC 9106 §5.3 官方 Argon2id 向量：m=32 KiB, t=3, p=4, secret/ad 非空。
        // 用同样的输入验证底层 BouncyCastle 实现，确保生产路径使用的算法正确。
        byte[] password = new byte[32];
        Arrays.fill(password, (byte) 0x01);
        byte[] salt = new byte[16];
        Arrays.fill(salt, (byte) 0x02);
        byte[] secret = new byte[8];
        Arrays.fill(secret, (byte) 0x03);
        byte[] ad = new byte[12];
        Arrays.fill(ad, (byte) 0x04);

        Argon2BytesGenerator generator = new Argon2BytesGenerator();
        generator.init(new Argon2Parameters.Builder(Argon2Parameters.ARGON2_id)
                .withVersion(Argon2Parameters.ARGON2_VERSION_13)
                .withIterations(3).withMemoryAsKB(32).withParallelism(4)
                .withSalt(salt).withSecret(secret).withAdditional(ad)
                .build());
        byte[] tag = new byte[32];
        generator.generateBytes(password, tag);

        assertThat(Hex.toHexString(tag))
                .isEqualTo("0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659");
    }

    @Test
    void argon2HashWrittenByNewApiIsAccepted() {
        String stored = NewApiPasswordVerifier.encodeArgon2id("secret123", salt(7));

        assertThat(stored).startsWith("$argon2id$v=19$m=19456,t=2,p=1$");
        assertThat(verifier.matches("secret123", stored)).isTrue();
        assertThat(verifier.matches("Secret123", stored)).isFalse();
        assertThat(verifier.matches("secret123 ", stored)).isFalse();
    }

    @Test
    void argon2WorksForUnicodeAndLongPasswords() {
        String[] passwords = {
                "中文密码测试123",
                "Admin@2024!",
                "a".repeat(128),
                "pass with space and émoji \uD83D\uDE00",
        };
        for (String password : passwords) {
            String stored = NewApiPasswordVerifier.encodeArgon2id(password, salt(password.length()));
            assertThat(verifier.matches(password, stored))
                    .as("Argon2id should accept %s", password)
                    .isTrue();
            assertThat(verifier.matches(password + "x", stored)).isFalse();
        }
    }

    @Test
    void deriveArgon2idMatchesBouncyCastleDirectly() {
        byte[] salt = salt(3);
        byte[] password = "secret123".getBytes(StandardCharsets.UTF_8);

        byte[] ours = NewApiPasswordVerifier.deriveArgon2id(password, salt);

        Argon2BytesGenerator generator = new Argon2BytesGenerator();
        generator.init(new Argon2Parameters.Builder(Argon2Parameters.ARGON2_id)
                .withVersion(Argon2Parameters.ARGON2_VERSION_13)
                .withIterations(2).withMemoryAsKB(19 * 1024).withParallelism(1)
                .withSalt(salt).build());
        byte[] expected = new byte[32];
        generator.generateBytes(password, expected);

        assertThat(ours).isEqualTo(expected);
    }

    @Test
    void argon2RejectsMalformedOrOutOfPolicyHashes() {
        String valid = NewApiPasswordVerifier.encodeArgon2id("secret123", salt(7));
        String[] parts = valid.split("\\$", -1);
        Base64.Encoder raw = Base64.getEncoder().withoutPadding();

        // 参数被篡改（与 new-api 不一致）必须拒绝，避免被超大内存参数拖垮
        assertThat(verifier.matches("secret123",
                valid.replace("m=19456,t=2,p=1", "m=1048576,t=2,p=1"))).isFalse();
        assertThat(verifier.matches("secret123",
                valid.replace("v=19", "v=16"))).isFalse();
        // 段数不足 / 盐或密钥长度不对 / 非 Base64
        assertThat(verifier.matches("secret123", "$argon2id$v=19$m=19456,t=2,p=1$")).isFalse();
        assertThat(verifier.matches("secret123",
                "$argon2id$v=19$m=19456,t=2,p=1$" + raw.encodeToString(new byte[8])
                        + "$" + parts[5])).isFalse();
        assertThat(verifier.matches("secret123",
                "$argon2id$v=19$m=19456,t=2,p=1$" + parts[4] + "$not-base64!")).isFalse();
        assertThat(verifier.matches("secret123", valid + "extra")).isFalse();
    }

    // ---- bcrypt（升级前的历史哈希）----

    @Test
    void bcryptHashesFromBeforeTheUpgradeStillWork() {
        String stored = bcrypt.encode("secret123");

        assertThat(stored).startsWith("$2");
        assertThat(verifier.matches("secret123", stored)).isTrue();
        assertThat(verifier.matches("wrong", stored)).isFalse();
    }

    @Test
    void matchesNeverThrowsForGarbageInput() {
        assertThat(verifier.matches("x", "")).isFalse();
        assertThat(verifier.matches("x", "plain-text")).isFalse();
        assertThat(verifier.matches(null, NewApiPasswordVerifier.encodeArgon2id("x", salt(1)))).isFalse();
        assertThat(verifier.matches("x", null)).isFalse();
        assertThat(verifier.matches(new String(new char[MAX_PASSWORD_LENGTH_PLUS_ONE]).replace('\0', 'a'),
                NewApiPasswordVerifier.encodeArgon2id("x", salt(1)))).isFalse();
    }

    private static final int MAX_PASSWORD_LENGTH_PLUS_ONE = 513;
}
