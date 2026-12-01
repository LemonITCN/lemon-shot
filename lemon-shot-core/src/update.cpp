// 自动更新：版本号、SHA-512、Ed25519 验签（RFC 8032）、base64、更新清单解析与下载地址。约定见 docs/update.md。
// Ed25519 按 TweetNaCl（公有领域）的做法实现验签部分；常量由 p = 2^255-19 现算（见 docs/update.md 末尾）。
#include "lemonshot_extras.h"
#include "internal.h"
#include "json_mini.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

#ifndef LEMONSHOT_VERSION_FULL
#define LEMONSHOT_VERSION_FULL LEMONSHOT_VERSION ".0"
#endif
#ifndef LEMONSHOT_RELEASE_BUILD
#define LEMONSHOT_RELEASE_BUILD 0
#endif

namespace {

// ---------------------------------------------------------------- 更新来源

const char *const kProduct = "LemonShot";
// 清单签名公钥（私钥在仓库 Secrets UPDATE_SIGNING_KEY，备份在维护者电脑「文稿/LemonShot-更新签名密钥」）
const uint8_t kUpdatePublicKey[32] = {0x67, 0xa9, 0x52, 0x64, 0x02, 0xc6, 0x72, 0xb8, 0x4c, 0xdf, 0x8b,
                                      0xd3, 0x06, 0xd7, 0x3f, 0x4a, 0x3e, 0x4e, 0x86, 0x7f, 0x23, 0x2c,
                                      0xc5, 0xa8, 0xb3, 0x47, 0x10, 0xf7, 0x0c, 0xf2, 0xf5, 0x31};
const char *const kPortalHttps = "https://product.lemonit.cn/lemon-shot/releases/";
const char *const kPortalHttp = "http://product.lemonit.cn/lemon-shot/releases/";
const char *const kGitHub = "https://github.com/LemonITCN/lemon-shot/releases/";

// ---------------------------------------------------------------- SHA-512

const uint64_t kSha512K[80] = {
    0x428a2f98d728ae22ULL, 0x7137449123ef65cdULL, 0xb5c0fbcfec4d3b2fULL, 0xe9b5dba58189dbbcULL,
    0x3956c25bf348b538ULL, 0x59f111f1b605d019ULL, 0x923f82a4af194f9bULL, 0xab1c5ed5da6d8118ULL,
    0xd807aa98a3030242ULL, 0x12835b0145706fbeULL, 0x243185be4ee4b28cULL, 0x550c7dc3d5ffb4e2ULL,
    0x72be5d74f27b896fULL, 0x80deb1fe3b1696b1ULL, 0x9bdc06a725c71235ULL, 0xc19bf174cf692694ULL,
    0xe49b69c19ef14ad2ULL, 0xefbe4786384f25e3ULL, 0x0fc19dc68b8cd5b5ULL, 0x240ca1cc77ac9c65ULL,
    0x2de92c6f592b0275ULL, 0x4a7484aa6ea6e483ULL, 0x5cb0a9dcbd41fbd4ULL, 0x76f988da831153b5ULL,
    0x983e5152ee66dfabULL, 0xa831c66d2db43210ULL, 0xb00327c898fb213fULL, 0xbf597fc7beef0ee4ULL,
    0xc6e00bf33da88fc2ULL, 0xd5a79147930aa725ULL, 0x06ca6351e003826fULL, 0x142929670a0e6e70ULL,
    0x27b70a8546d22ffcULL, 0x2e1b21385c26c926ULL, 0x4d2c6dfc5ac42aedULL, 0x53380d139d95b3dfULL,
    0x650a73548baf63deULL, 0x766a0abb3c77b2a8ULL, 0x81c2c92e47edaee6ULL, 0x92722c851482353bULL,
    0xa2bfe8a14cf10364ULL, 0xa81a664bbc423001ULL, 0xc24b8b70d0f89791ULL, 0xc76c51a30654be30ULL,
    0xd192e819d6ef5218ULL, 0xd69906245565a910ULL, 0xf40e35855771202aULL, 0x106aa07032bbd1b8ULL,
    0x19a4c116b8d2d0c8ULL, 0x1e376c085141ab53ULL, 0x2748774cdf8eeb99ULL, 0x34b0bcb5e19b48a8ULL,
    0x391c0cb3c5c95a63ULL, 0x4ed8aa4ae3418acbULL, 0x5b9cca4f7763e373ULL, 0x682e6ff3d6b2b8a3ULL,
    0x748f82ee5defb2fcULL, 0x78a5636f43172f60ULL, 0x84c87814a1f0ab72ULL, 0x8cc702081a6439ecULL,
    0x90befffa23631e28ULL, 0xa4506cebde82bde9ULL, 0xbef9a3f7b2c67915ULL, 0xc67178f2e372532bULL,
    0xca273eceea26619cULL, 0xd186b8c721c0c207ULL, 0xeada7dd6cde0eb1eULL, 0xf57d4f7fee6ed178ULL,
    0x06f067aa72176fbaULL, 0x0a637dc5a2c898a6ULL, 0x113f9804bef90daeULL, 0x1b710b35131c471bULL,
    0x28db77f523047d84ULL, 0x32caab7b40c72493ULL, 0x3c9ebe0a15c9bebcULL, 0x431d67c49c100d4cULL,
    0x4cc5d4becb3e42b6ULL, 0x597f299cfc657e2aULL, 0x5fcb6fab3ad6faecULL, 0x6c44198c4a475817ULL,
};
const uint64_t kSha512H[8] = {0x6a09e667f3bcc908ULL, 0xbb67ae8584caa73bULL, 0x3c6ef372fe94f82bULL,
                              0xa54ff53a5f1d36f1ULL, 0x510e527fade682d1ULL, 0x9b05688c2b3e6c1fULL,
                              0x1f83d9abfb41bd6bULL, 0x5be0cd19137e2179ULL};

inline uint64_t ror64(uint64_t x, int c) { return (x >> c) | (x << (64 - c)); }

void sha512_block(uint64_t h[8], const uint8_t *p) {
    uint64_t w[80];
    for (int i = 0; i < 16; ++i) {
        uint64_t v = 0;
        for (int j = 0; j < 8; ++j) v = (v << 8) | p[i * 8 + j];
        w[i] = v;
    }
    for (int i = 16; i < 80; ++i) {
        uint64_t s0 = ror64(w[i - 15], 1) ^ ror64(w[i - 15], 8) ^ (w[i - 15] >> 7);
        uint64_t s1 = ror64(w[i - 2], 19) ^ ror64(w[i - 2], 61) ^ (w[i - 2] >> 6);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint64_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (int i = 0; i < 80; ++i) {
        uint64_t S1 = ror64(e, 14) ^ ror64(e, 18) ^ ror64(e, 41);
        uint64_t ch = (e & f) ^ (~e & g);
        uint64_t t1 = hh + S1 + ch + kSha512K[i] + w[i];
        uint64_t S0 = ror64(a, 28) ^ ror64(a, 34) ^ ror64(a, 39);
        uint64_t mj = (a & b) ^ (a & c) ^ (b & c);
        uint64_t t2 = S0 + mj;
        hh = g;
        g = f;
        f = e;
        e = d + t1;
        d = c;
        c = b;
        b = a;
        a = t1 + t2;
    }
    h[0] += a;
    h[1] += b;
    h[2] += c;
    h[3] += d;
    h[4] += e;
    h[5] += f;
    h[6] += g;
    h[7] += hh;
}

// 两段拼接的 SHA-512（Ed25519 要算 SHA-512(R ‖ A ‖ M)，不想为此复制整条消息）
void sha512_parts(const uint8_t *a, size_t an, const uint8_t *b, size_t bn, uint8_t out[64]) {
    uint64_t h[8];
    std::memcpy(h, kSha512H, sizeof h);
    uint8_t blk[128];
    size_t fill = 0;
    uint64_t total = (uint64_t)an + bn;
    auto feed = [&](const uint8_t *p, size_t n) {
        while (n > 0) {
            size_t take = 128 - fill;
            if (take > n) take = n;
            std::memcpy(blk + fill, p, take);
            fill += take;
            p += take;
            n -= take;
            if (fill == 128) {
                sha512_block(h, blk);
                fill = 0;
            }
        }
    };
    feed(a, an);
    feed(b, bn);
    blk[fill++] = 0x80;
    if (fill > 112) {
        std::memset(blk + fill, 0, 128 - fill);
        sha512_block(h, blk);
        fill = 0;
    }
    std::memset(blk + fill, 0, 128 - fill);
    uint64_t bits = total * 8;  // 长度 < 2^61 字节，高 64 位恒为 0
    for (int i = 0; i < 8; ++i) blk[127 - i] = (uint8_t)(bits >> (8 * i));
    sha512_block(h, blk);
    for (int i = 0; i < 8; ++i)
        for (int j = 0; j < 8; ++j) out[i * 8 + j] = (uint8_t)(h[i] >> (56 - 8 * j));
}

// ---------------------------------------------------------------- Ed25519 验签

typedef int64_t gf[16];

const gf kGf0 = {0};
const gf kGf1 = {1};
const gf kD = {0x78a3, 0x1359, 0x4dca, 0x75eb, 0xd8ab, 0x4141, 0x0a4d, 0x0070,
               0xe898, 0x7779, 0x4079, 0x8cc7, 0xfe73, 0x2b6f, 0x6cee, 0x5203};
const gf kD2 = {0xf159, 0x26b2, 0x9b94, 0xebd6, 0xb156, 0x8283, 0x149a, 0x00e0,
                0xd130, 0xeef3, 0x80f2, 0x198e, 0xfce7, 0x56df, 0xd9dc, 0x2406};
const gf kX = {0xd51a, 0x8f25, 0x2d60, 0xc956, 0xa7b2, 0x9525, 0xc760, 0x692c,
               0xdc5c, 0xfdd6, 0xe231, 0xc0a4, 0x53fe, 0xcd6e, 0x36d3, 0x2169};
const gf kY = {0x6658, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666,
               0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666};
const gf kI = {0xa0b0, 0x4a0e, 0x1b27, 0xc4ee, 0xe478, 0xad2f, 0x1806, 0x2f43,
               0xd7a7, 0x3dfb, 0x0099, 0x2b4d, 0xdf0b, 0x4fc1, 0x2480, 0x2b83};
const int64_t kL[32] = {0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58, 0xd6, 0x9c, 0xf7,
                        0xa2, 0xde, 0xf9, 0xde, 0x14, 0,    0,    0,    0,    0,    0,
                        0,    0,    0,    0,    0,    0,    0,    0,    0,    0x10};

void gset(gf r, const gf a) {
    for (int i = 0; i < 16; ++i) r[i] = a[i];
}

void car25519(gf o) {
    for (int i = 0; i < 16; ++i) {
        o[i] += (int64_t)1 << 16;
        int64_t c = o[i] >> 16;  // 算术右移（clang / MSVC / GCC 都是）
        if (i < 15) o[i + 1] += c - 1;
        else o[0] += 38 * (c - 1);
        o[i] -= c * 65536;
    }
}

void sel25519(gf p, gf q, int b) {
    int64_t c = ~(int64_t)(b - 1);
    for (int i = 0; i < 16; ++i) {
        int64_t t = c & (p[i] ^ q[i]);
        p[i] ^= t;
        q[i] ^= t;
    }
}

void pack25519(uint8_t *o, const gf n) {
    gf m, t;
    gset(t, n);
    car25519(t);
    car25519(t);
    car25519(t);
    for (int j = 0; j < 2; ++j) {
        m[0] = t[0] - 0xffed;
        for (int i = 1; i < 15; ++i) {
            m[i] = t[i] - 0xffff - ((m[i - 1] >> 16) & 1);
            m[i - 1] &= 0xffff;
        }
        m[15] = t[15] - 0x7fff - ((m[14] >> 16) & 1);
        int b = (int)((m[15] >> 16) & 1);
        m[14] &= 0xffff;
        sel25519(t, m, 1 - b);
    }
    for (int i = 0; i < 16; ++i) {
        o[2 * i] = (uint8_t)(t[i] & 0xff);
        o[2 * i + 1] = (uint8_t)((t[i] >> 8) & 0xff);
    }
}

bool eq32(const uint8_t *a, const uint8_t *b) {
    uint8_t d = 0;
    for (int i = 0; i < 32; ++i) d |= a[i] ^ b[i];
    return d == 0;
}

bool neq25519(const gf a, const gf b) {
    uint8_t c[32], d[32];
    pack25519(c, a);
    pack25519(d, b);
    return !eq32(c, d);
}

uint8_t par25519(const gf a) {
    uint8_t d[32];
    pack25519(d, a);
    return d[0] & 1;
}

void unpack25519(gf o, const uint8_t *n) {
    for (int i = 0; i < 16; ++i) o[i] = n[2 * i] + ((int64_t)n[2 * i + 1] << 8);
    o[15] &= 0x7fff;
}

void A(gf o, const gf a, const gf b) {
    for (int i = 0; i < 16; ++i) o[i] = a[i] + b[i];
}
void Z(gf o, const gf a, const gf b) {
    for (int i = 0; i < 16; ++i) o[i] = a[i] - b[i];
}
void M(gf o, const gf a, const gf b) {
    int64_t t[31];
    for (int i = 0; i < 31; ++i) t[i] = 0;
    for (int i = 0; i < 16; ++i)
        for (int j = 0; j < 16; ++j) t[i + j] += a[i] * b[j];
    for (int i = 0; i < 15; ++i) t[i] += 38 * t[i + 16];
    for (int i = 0; i < 16; ++i) o[i] = t[i];
    car25519(o);
    car25519(o);
}
void S(gf o, const gf a) { M(o, a, a); }

void inv25519(gf o, const gf in) {
    gf c;
    gset(c, in);
    for (int a = 253; a >= 0; --a) {
        S(c, c);
        if (a != 2 && a != 4) M(c, c, in);
    }
    gset(o, c);
}

void pow2523(gf o, const gf in) {
    gf c;
    gset(c, in);
    for (int a = 250; a >= 0; --a) {
        S(c, c);
        if (a != 1) M(c, c, in);
    }
    gset(o, c);
}

void padd(gf p[4], gf q[4]) {
    gf a, b, c, d, t, e, f, g, h;
    Z(a, p[1], p[0]);
    Z(t, q[1], q[0]);
    M(a, a, t);
    A(b, p[0], p[1]);
    A(t, q[0], q[1]);
    M(b, b, t);
    M(c, p[3], q[3]);
    M(c, c, kD2);
    M(d, p[2], q[2]);
    A(d, d, d);
    Z(e, b, a);
    Z(f, d, c);
    A(g, d, c);
    A(h, b, a);
    M(p[0], e, f);
    M(p[1], h, g);
    M(p[2], g, f);
    M(p[3], e, h);
}

void cswap(gf p[4], gf q[4], uint8_t b) {
    for (int i = 0; i < 4; ++i) sel25519(p[i], q[i], b);
}

void ppack(uint8_t *r, gf p[4]) {
    gf tx, ty, zi;
    inv25519(zi, p[2]);
    M(tx, p[0], zi);
    M(ty, p[1], zi);
    pack25519(r, ty);
    r[31] ^= (uint8_t)(par25519(tx) << 7);
}

void scalarmult(gf p[4], gf q[4], const uint8_t *s) {
    gset(p[0], kGf0);
    gset(p[1], kGf1);
    gset(p[2], kGf1);
    gset(p[3], kGf0);
    for (int i = 255; i >= 0; --i) {
        uint8_t b = (s[i / 8] >> (i & 7)) & 1;
        cswap(p, q, b);
        padd(q, p);
        padd(p, p);
        cswap(p, q, b);
    }
}

void scalarbase(gf p[4], const uint8_t *s) {
    gf q[4];
    gset(q[0], kX);
    gset(q[1], kY);
    gset(q[2], kGf1);
    M(q[3], kX, kY);
    scalarmult(p, q, s);
}

void modL(uint8_t *r, int64_t x[64]) {
    int64_t carry;
    for (int i = 63; i >= 32; --i) {
        carry = 0;
        int j;
        for (j = i - 32; j < i - 12; ++j) {
            x[j] += carry - 16 * x[i] * kL[j - (i - 32)];
            carry = (x[j] + 128) >> 8;
            x[j] -= carry * 256;
        }
        x[j] += carry;
        x[i] = 0;
    }
    carry = 0;
    for (int j = 0; j < 32; ++j) {
        x[j] += carry - (x[31] >> 4) * kL[j];
        carry = x[j] >> 8;
        x[j] &= 255;
    }
    for (int j = 0; j < 32; ++j) x[j] -= carry * kL[j];
    for (int i = 0; i < 32; ++i) {
        x[i + 1] += x[i] >> 8;
        r[i] = (uint8_t)(x[i] & 255);
    }
}

void reduce(uint8_t *r) {
    int64_t x[64];
    for (int i = 0; i < 64; ++i) x[i] = (int64_t)r[i];
    for (int i = 0; i < 64; ++i) r[i] = 0;
    modL(r, x);
}

// 解出公钥点并取负（验签算 [h](-A) + [S]B）
bool unpackneg(gf r[4], const uint8_t p[32]) {
    gf t, chk, num, den, den2, den4, den6;
    gset(r[2], kGf1);
    unpack25519(r[1], p);
    S(num, r[1]);
    M(den, num, kD);
    Z(num, num, r[2]);
    A(den, r[2], den);
    S(den2, den);
    S(den4, den2);
    M(den6, den4, den2);
    M(t, den6, num);
    M(t, t, den);
    pow2523(t, t);
    M(t, t, num);
    M(t, t, den);
    M(t, t, den);
    M(r[0], t, den);
    S(chk, r[0]);
    M(chk, chk, den);
    if (neq25519(chk, num)) M(r[0], r[0], kI);
    S(chk, r[0]);
    M(chk, chk, den);
    if (neq25519(chk, num)) return false;
    if (par25519(r[0]) == (p[31] >> 7)) Z(r[0], kGf0, r[0]);
    M(r[3], r[0], r[1]);
    return true;
}

// S 必须小于群阶 L（拒绝可塑签名）
bool scalar_canonical(const uint8_t s[32]) {
    for (int i = 31; i >= 0; --i) {
        if (s[i] < kL[i]) return true;
        if (s[i] > kL[i]) return false;
    }
    return false;  // 等于 L
}

// ---------------------------------------------------------------- 杂项

int b64val(int c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+' || c == '-') return 62;
    if (c == '/' || c == '_') return 63;
    return -1;
}

void copy_field(char *dst, size_t cap, const std::string &src) {
    size_t n = src.size() < cap - 1 ? src.size() : cap - 1;
    std::memcpy(dst, src.data(), n);
    dst[n] = 0;
}

char *dup_string(const std::string &s) {
    char *p = (char *)std::malloc(s.size() + 1);
    if (!p) return nullptr;
    std::memcpy(p, s.c_str(), s.size() + 1);
    return p;
}

bool is_hex64(const std::string &s) {
    if (s.size() != 64) return false;
    for (char c : s)
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
    return true;
}

// 文件名只许字母数字和 . _ -（清单是签过名的，这里再防一道路径穿越）
bool safe_file_name(const std::string &s) {
    if (s.empty() || s.size() > 120 || s[0] == '.') return false;
    for (char c : s)
        if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '.' ||
              c == '_' || c == '-'))
            return false;
    return true;
}

bool safe_version(const std::string &s) {
    if (s.empty() || s.size() > 30) return false;
    for (char c : s)
        if (!((c >= '0' && c <= '9') || c == '.')) return false;
    return true;
}

const char *env_base() {
    const char *e = std::getenv("LEMONSHOT_UPDATE_BASE");
    return (e && *e) ? e : nullptr;
}

}  // namespace

extern "C" {

const char *ls_version_full(void) { return LEMONSHOT_VERSION_FULL; }

int32_t ls_version_is_release(void) { return LEMONSHOT_RELEASE_BUILD ? 1 : 0; }

int32_t ls_version_compare(const char *a, const char *b) {
    if (!a) a = "";
    if (!b) b = "";
    while (*a || *b) {
        unsigned long long x = 0, y = 0;
        while (*a >= '0' && *a <= '9') x = x * 10 + (unsigned long long)(*a++ - '0');
        while (*b >= '0' && *b <= '9') y = y * 10 + (unsigned long long)(*b++ - '0');
        if (x != y) return x < y ? -1 : 1;
        while (*a && (*a < '0' || *a > '9')) ++a;
        while (*b && (*b < '0' || *b > '9')) ++b;
    }
    return 0;
}

void ls_sha512(const void *data, size_t size, uint8_t out[64]) {
    sha512_parts((const uint8_t *)data, size, nullptr, 0, out);
}

int32_t ls_ed25519_verify(const uint8_t signature[64], const void *message, size_t size,
                          const uint8_t public_key[32]) {
    if (!signature || !public_key || (!message && size)) return 0;
    if (!scalar_canonical(signature + 32)) return 0;
    gf p[4], q[4];
    if (!unpackneg(q, public_key)) return 0;
    uint8_t ra[64], h[64], t[32];
    std::memcpy(ra, signature, 32);
    std::memcpy(ra + 32, public_key, 32);
    sha512_parts(ra, 64, (const uint8_t *)message, size, h);
    reduce(h);
    scalarmult(p, q, h);
    scalarbase(q, signature + 32);
    padd(p, q);
    ppack(t, p);
    return eq32(signature, t) ? 1 : 0;
}

int32_t ls_base64_decode(const char *text, uint8_t *out, int32_t out_capacity) {
    if (!text || !out) return -1;
    uint32_t acc = 0;
    int bits = 0;
    int32_t n = 0;
    for (const char *p = text; *p; ++p) {
        unsigned char c = (unsigned char)*p;
        if (c == '=' ) break;
        if (c == ' ' || c == '\n' || c == '\r' || c == '\t') continue;
        int v = b64val(c);
        if (v < 0) return -1;
        acc = (acc << 6) | (uint32_t)v;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            if (n >= out_capacity) return -1;
            out[n++] = (uint8_t)((acc >> bits) & 0xff);
        }
    }
    return n;
}

int32_t ls_update_parse(const void *manifest, size_t size, const char *signature_b64, const char *public_key_b64,
                        const char *current_version, const char *asset_key, const char *lang,
                        ls_update_info *out) {
    if (!out) return LS_UPDATE_BAD_MANIFEST;
    std::memset(out, 0, sizeof *out);
    if (!manifest || !size || !signature_b64) return LS_UPDATE_BAD_SIGNATURE;

    uint8_t pub[32];
    const uint8_t *key = kUpdatePublicKey;
    const char *env_key = std::getenv("LEMONSHOT_UPDATE_PUBKEY");
    if (public_key_b64 && *public_key_b64) {
        if (ls_base64_decode(public_key_b64, pub, 32) != 32) return LS_UPDATE_BAD_SIGNATURE;
        key = pub;
    } else if (env_key && *env_key && env_base()) {  // 只在同时指定了测试来源时认测试公钥
        if (ls_base64_decode(env_key, pub, 32) != 32) return LS_UPDATE_BAD_SIGNATURE;
        key = pub;
    }
    uint8_t sig[66];
    if (ls_base64_decode(signature_b64, sig, (int32_t)sizeof sig) != 64) return LS_UPDATE_BAD_SIGNATURE;
    if (!ls_ed25519_verify(sig, manifest, size, key)) return LS_UPDATE_BAD_SIGNATURE;

    lsjson::Value root;
    lsjson::Parser parser((const char *)manifest, size);
    if (!parser.parse(root) || root.type != lsjson::Value::Object) return LS_UPDATE_BAD_MANIFEST;
    if (root["product"].as_string() != kProduct) return LS_UPDATE_BAD_MANIFEST;
    std::string version = root["version"].as_string();
    if (!safe_version(version)) return LS_UPDATE_BAD_MANIFEST;
    copy_field(out->version, sizeof out->version, version);
    std::string tag = root["tag"].as_string();
    if (tag.empty()) tag = "v" + version;
    copy_field(out->tag, sizeof out->tag, tag);
    copy_field(out->published_at, sizeof out->published_at, root["publishedAt"].as_string());

    // 更新说明：notes[lang]（"zh-Hans" / "en"），没有就退回 zh-Hans；数组每项一行
    const lsjson::Value &notes = root["notes"];
    const lsjson::Value *pick = &notes[lang && *lang ? lang : "zh-Hans"];
    if (pick->type != lsjson::Value::Array || pick->arr.empty()) pick = &notes["zh-Hans"];
    std::string text;
    if (pick->type == lsjson::Value::Array)
        for (const auto &line : pick->arr) {
            if (line.type != lsjson::Value::String || line.str.empty()) continue;
            if (!text.empty()) text += '\n';
            text += line.str;
        }
    out->notes = text.empty() ? nullptr : dup_string(text);

    int32_t cmp = ls_version_compare(version.c_str(), current_version ? current_version : "");
    const lsjson::Value &asset = root["assets"][asset_key ? asset_key : ""];
    if (asset.type != lsjson::Value::Object) return LS_UPDATE_NO_ASSET;
    std::string name = asset["name"].as_string();
    std::string sha = asset["sha256"].as_string();
    double sz = asset["size"].type == lsjson::Value::Number ? asset["size"].num : 0;
    if (!safe_file_name(name) || !is_hex64(sha) || sz <= 0) return LS_UPDATE_NO_ASSET;
    copy_field(out->asset_name, sizeof out->asset_name, name);
    copy_field(out->asset_sha256, sizeof out->asset_sha256, sha);
    out->asset_size = (int64_t)sz;
    return cmp > 0 ? LS_UPDATE_NEWER : LS_UPDATE_CURRENT;
}

void ls_update_info_free(ls_update_info *info) {
    if (!info) return;
    std::free(info->notes);
    info->notes = nullptr;
}

int32_t ls_update_source_count(void) { return env_base() ? 1 : 3; }

char *ls_update_url(int32_t source, int32_t kind, const ls_update_info *info) {
    std::string url;
    const char *test = env_base();
    if (test) {
        if (source != 0) return nullptr;
        url = test;
        if (!url.empty() && url.back() != '/') url += '/';
        if (kind == LS_UPDATE_URL_MANIFEST) url += "latest.json";
        else if (kind == LS_UPDATE_URL_SIGNATURE) url += "latest.json.sig";
        else if (info) url += std::string(info->version) + "/" + info->asset_name;
        else return nullptr;
        return dup_string(url);
    }
    if (source < 0 || source > 2) return nullptr;
    if (kind == LS_UPDATE_URL_ASSET && !info) return nullptr;
    if (source == 1) {  // GitHub Releases：清单也作为附件挂在每个 Release 上
        url = kGitHub;
        if (kind == LS_UPDATE_URL_MANIFEST) url += "latest/download/latest.json";
        else if (kind == LS_UPDATE_URL_SIGNATURE) url += "latest/download/latest.json.sig";
        else url += std::string("download/") + info->tag + "/" + info->asset_name;
        return dup_string(url);
    }
    url = source == 0 ? kPortalHttps : kPortalHttp;
    if (kind == LS_UPDATE_URL_MANIFEST) url += "latest.json";
    else if (kind == LS_UPDATE_URL_SIGNATURE) url += "latest.json.sig";
    else url += std::string(info->version) + "/" + info->asset_name;
    return dup_string(url);
}

}  // extern "C"
