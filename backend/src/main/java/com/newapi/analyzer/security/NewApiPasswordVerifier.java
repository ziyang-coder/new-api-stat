package com.newapi.analyzer.security;

import org.bouncycastle.crypto.generators.Argon2BytesGenerator;
import org.bouncycastle.crypto.params.Argon2Parameters;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.security.crypto.bcrypt.BCryptPasswordEncoder;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Base64;

/**
 * 校验 new-api 存储在 users.password 中的密码哈希。
 *
 * <p>new-api 自 v1.0.0-rc.34（commit 0973dc2b8 "feat(security): harden account binding and
 * password changes"）起不再写入 bcrypt，改为写入 Argon2id：
 * <pre>$argon2id$v=19$m=19456,t=2,p=1$&lt;base64(salt)&gt;$&lt;base64(key)&gt;</pre>
 * 盐 16 字节、密钥 32 字节、无填充 Raw 标准 Base64（参数见 new-api 的
 * common/account_password.go）。升级前留下的历史 bcrypt 哈希仍然可以登录，new-api 只在
 * 用户主动改密时才把记录改写成 Argon2id，不会批量重写已有用户的哈希。
 *
 * <p>因此本应用必须同时支持两种格式，否则 new-api 升级后改过密码或新建的账号会始终提示
 * “用户名或密码错误”。判定方式与 new-api 的 common.ValidatePasswordAndHash 保持一致：
 * 以 {@code $argon2id$} 前缀区分，其余一律按 bcrypt 校验。
 *
 * <p>Argon2id 由 BouncyCastle 实现（已通过 RFC 9106 官方向量），这里只负责解析哈希串、
 * 限定参数与长度上限，避免恶意哈希触发超大内存/时间开销。
 */
@Component
public class NewApiPasswordVerifier implements PasswordEncoder {

    /** new-api 固定使用的 Argon2id 参数；与服务端不一致的哈希一律拒绝。 */
    static final int ARGON2_MEMORY_KIB = 19 * 1024;
    static final int ARGON2_ITERATIONS = 2;
    static final int ARGON2_PARALLELISM = 1;
    static final int ARGON2_SALT_BYTES = 16;
    static final int ARGON2_KEY_BYTES = 32;

    private static final String ARGON2_PREFIX = "$argon2id$";
    private static final String ARGON2_VERSION = "v=19";
    private static final String ARGON2_PARAMS =
            "m=" + ARGON2_MEMORY_KIB + ",t=" + ARGON2_ITERATIONS + ",p=" + ARGON2_PARALLELISM;
    /** new-api 自身的上限：128 个字符，UTF-8 最多 4 字节/字符。 */
    private static final int MAX_PASSWORD_BYTES = 128 * 4;
    private static final int MAX_HASH_LENGTH = 256;

    /** bcrypt 分支。BCryptPasswordEncoder 无状态（每次校验自带盐），直接内建即可，
      *  不依赖 Spring 容器里的同名 Bean，避免与 SecurityConfig 里的 PasswordEncoder
      *  Bean 形成构造器循环依赖。 */
    private BCryptPasswordEncoder bcrypt = new BCryptPasswordEncoder();

    @Autowired
    public NewApiPasswordVerifier() {
    }

    /** 供测试注入自定义编码器（如指定 cost）。 */
    NewApiPasswordVerifier(BCryptPasswordEncoder bcrypt) {
        if (bcrypt != null) {
            this.bcrypt = bcrypt;
        }
    }

    @Override
    public String encode(CharSequence rawPassword) {
        throw new UnsupportedOperationException("本应用只读校验 new-api 的密码，不负责写入");
    }

    /**
     * 校验明文密码与 new-api 存储的哈希是否匹配。任何格式错误都返回 false，不抛异常。
     */
    @Override
    public boolean matches(CharSequence rawPassword, String encodedPassword) {
        if (rawPassword == null || encodedPassword == null || encodedPassword.isEmpty()) {
            return false;
        }
        String password = rawPassword.toString();
        if (encodedPassword.startsWith(ARGON2_PREFIX)) {
            return matchesArgon2id(password, encodedPassword);
        }
        return bcrypt.matches(password, encodedPassword);
    }

    @Override
    public boolean upgradeEncoding(String encodedPassword) {
        return false;
    }

    private boolean matchesArgon2id(String password, String encoded) {
        byte[] passwordBytes = password.getBytes(StandardCharsets.UTF_8);
        if (passwordBytes.length > MAX_PASSWORD_BYTES || encoded.length() > MAX_HASH_LENGTH) {
            return false;
        }
        // 固定 6 段："" / "argon2id" / "v=19" / "m=19456,t=2,p=1" / salt / key
        String[] parts = encoded.split("\\$", -1);
        if (parts.length != 6
                || !parts[0].isEmpty()
                || !"argon2id".equals(parts[1])
                || !ARGON2_VERSION.equals(parts[2])
                || !ARGON2_PARAMS.equals(parts[3])) {
            return false;
        }
        byte[] salt;
        byte[] expected;
        try {
            salt = Base64.getDecoder().decode(parts[4]);
            expected = Base64.getDecoder().decode(parts[5]);
        } catch (IllegalArgumentException e) {
            return false;
        }
        if (salt.length != ARGON2_SALT_BYTES || expected.length != ARGON2_KEY_BYTES) {
            return false;
        }

        byte[] actual = deriveArgon2id(passwordBytes, salt);
        return MessageDigest.isEqual(actual, expected);
    }

    /**
     * 用 new-api 的固定参数计算 Argon2id 派生密钥。
     */
    public static byte[] deriveArgon2id(byte[] password, byte[] salt) {
        Argon2Parameters parameters = new Argon2Parameters.Builder(Argon2Parameters.ARGON2_id)
                .withVersion(Argon2Parameters.ARGON2_VERSION_13)
                .withIterations(ARGON2_ITERATIONS)
                .withMemoryAsKB(ARGON2_MEMORY_KIB)
                .withParallelism(ARGON2_PARALLELISM)
                .withSalt(salt)
                .build();
        Argon2BytesGenerator generator = new Argon2BytesGenerator();
        generator.init(parameters);
        byte[] key = new byte[ARGON2_KEY_BYTES];
        generator.generateBytes(password, key);
        return key;
    }

    /**
     * 按 new-api 的格式生成一个 Argon2id 哈希串（供测试与运维脚本使用）。
     */
    public static String encodeArgon2id(String rawPassword, byte[] salt) {
        byte[] key = deriveArgon2id(rawPassword.getBytes(StandardCharsets.UTF_8), salt);
        Base64.Encoder encoder = Base64.getEncoder().withoutPadding();
        return ARGON2_PREFIX + ARGON2_VERSION + "$" + ARGON2_PARAMS
                + "$" + encoder.encodeToString(salt)
                + "$" + encoder.encodeToString(key);
    }
}
