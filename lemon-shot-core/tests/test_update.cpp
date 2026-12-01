// 自动更新：版本比较、SHA-512、Ed25519（RFC 8032 向量 + Python cryptography 生成的签名）、清单解析、下载地址。
#include "lemonshot_extras.h"
#include "test.h"

#include <cstdlib>
#include <string>
#include <vector>

namespace {

std::vector<uint8_t> unhex(const std::string &s) {
    std::vector<uint8_t> v;
    for (size_t i = 0; i + 1 < s.size(); i += 2) v.push_back((uint8_t)std::strtoul(s.substr(i, 2).c_str(), nullptr, 16));
    return v;
}

std::string hex(const uint8_t *p, int n) {
    std::string o;
    char b[3];
    for (int i = 0; i < n; ++i) {
        std::snprintf(b, sizeof b, "%02x", p[i]);
        o += b;
    }
    return o;
}

bool verify_hex(const char *pub, const char *msg, const char *sig) {
    auto p = unhex(pub), m = unhex(msg), s = unhex(sig);
    return ls_ed25519_verify(s.data(), m.data(), m.size(), p.data()) == 1;
}

std::string take(char *p) {
    std::string s = p ? p : "";
    ls_free(p);
    return s;
}

const char *kManifest =
    "{\"schema\":1,\"product\":\"LemonShot\",\"version\":\"0.1.0.14\",\"tag\":\"v0.1.0.14\",\"commit\":\"abc1234\","
    "\"publishedAt\":\"2026-12-01T08:00:00Z\",\"notes\":{\"zh-Hans\":[\"截图层支持自动更新\",\"修好了一个问题\"],"
    "\"en\":[\"Auto update\",\"Fixed a bug\"]},\"assets\":{\"macos\":{\"name\":\"LemonShot-0.1.0.14-macOS.zip\","
    "\"size\":4200000,\"sha256\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"},"
    "\"windows-x64\":{\"name\":\"LemonShot-0.1.0.14-Windows-x64.exe\",\"size\":15000000,"
    "\"sha256\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}}}";
const char *kManifestPub = "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=";
const char *kManifestSig =
    "WBM1e7y3suwofgipxPXF4I2lu8YqsTaVKXQyXGzgDBwN+CF2s87bbX7klx8LYAI9cjD1n2HHz7lxw16upvjHBA==";

}  // namespace

TEST(update_version_compare) {
    CHECK_EQ(ls_version_compare("0.1.0.14", "0.1.0.9"), 1);
    CHECK_EQ(ls_version_compare("0.1.0.9", "0.1.0.14"), -1);
    CHECK_EQ(ls_version_compare("0.1.0", "0.1.0.0"), 0);
    CHECK_EQ(ls_version_compare("0.2.0", "0.1.0.99"), 1);
    CHECK_EQ(ls_version_compare("1.10", "1.9.9"), 1);
    CHECK_EQ(ls_version_compare("", "0"), 0);
    CHECK(std::string(ls_version_full()).find(ls_version()) == 0);
}

TEST(update_sha512_vectors) {
    uint8_t h[64];
    ls_sha512("abc", 3, h);
    CHECK_STR(hex(h, 64), "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd"
                          "454d4423643ce80e2a9ac94fa54ca49f");
    std::string a112(112, 'a');  // 填充正好跨块
    ls_sha512(a112.data(), a112.size(), h);
    CHECK_STR(hex(h, 64), "c01d080efd492776a1c43bd23dd99d0a2e626d481e16782e75d54c2503b5dc32bd05f0f1ba33e568b88fd2d970929b"
                          "719ecbb152f58f130a407c8830604b70ca");
    std::vector<uint8_t> big(1000);
    for (int i = 0; i < 1000; ++i) big[i] = (uint8_t)((i * 7 + 3) & 0xff);
    ls_sha512(big.data(), big.size(), h);
    CHECK_STR(hex(h, 64), "00e36fccf193e59697a92b5ab24666ce6326d7fa16bf10832d0991ddc591112e9dfa6a636950ed9c4d67344a7606"
                          "54c2ff7785e1d60094d651038735b5dccabd");
}

TEST(update_ed25519_rfc8032) {
    CHECK(verify_hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
                     "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd2"
                     "5bf5f0595bbe24655141438e7a100b"));
    CHECK(verify_hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
                     "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c38"
                     "7b2eaeb4302aeeb00d291612bb0c00"));
    CHECK(verify_hex("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82",
                     "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a"
                     "7c15e9716ed28dc027beceea1ec40a"));
    // 改一位消息、签名、公钥都要失败
    CHECK(!verify_hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "73",
                      "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c"
                      "387b2eaeb4302aeeb00d291612bb0c00"));
    CHECK(!verify_hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
                      "93a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c"
                      "387b2eaeb4302aeeb00d291612bb0c00"));
    CHECK(!verify_hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "72",
                      "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c"
                      "387b2eaeb4302aeeb00d291612bb0c00"));
    // 长消息（跨多个 SHA-512 块）
    std::vector<uint8_t> big(1000);
    for (int i = 0; i < 1000; ++i) big[i] = (uint8_t)((i * 7 + 3) & 0xff);
    auto pub = unhex("03a107bff3ce10be1d70dd18e74bc09967e4d6309ba50d5f1ddc8664125531b8");
    auto sig = unhex("57f3ec07f8bbd550466b91c7aac979a19ac84a090cc067df8a713a7504a8925c33aab66751857c528b2ec9db03cb2e558325"
                     "ad1c329cf30876fb895399baac07");
    CHECK_EQ(ls_ed25519_verify(sig.data(), big.data(), big.size(), pub.data()), 1);
    big[999] ^= 1;
    CHECK_EQ(ls_ed25519_verify(sig.data(), big.data(), big.size(), pub.data()), 0);
}

TEST(update_base64) {
    uint8_t out[64];
    CHECK_EQ(ls_base64_decode("aGVsbG8=", out, 64), 5);
    CHECK(std::string((char *)out, 5) == "hello");
    CHECK_EQ(ls_base64_decode(" aGVs\nbG8 ", out, 64), 5);
    CHECK_EQ(ls_base64_decode("aGVsbG8=", out, 4), -1);
    CHECK_EQ(ls_base64_decode("a*b", out, 64), -1);
}

TEST(update_manifest_parse) {
    size_t n = std::strlen(kManifest);
    ls_update_info info;
    CHECK_EQ(ls_update_parse(kManifest, n, kManifestSig, kManifestPub, "0.1.0.13", "macos", "en", &info), LS_UPDATE_NEWER);
    CHECK_STR(info.version, "0.1.0.14");
    CHECK_STR(info.tag, "v0.1.0.14");
    CHECK_STR(info.asset_name, "LemonShot-0.1.0.14-macOS.zip");
    CHECK_EQ(info.asset_size, 4200000);
    CHECK_STR(info.notes ? info.notes : "", "Auto update\nFixed a bug");
    CHECK_STR(take(ls_update_url(0, LS_UPDATE_URL_ASSET, &info)),
              "https://product.lemonit.cn/lemon-shot/releases/0.1.0.14/LemonShot-0.1.0.14-macOS.zip");
    CHECK_STR(take(ls_update_url(1, LS_UPDATE_URL_ASSET, &info)),
              "https://github.com/LemonITCN/lemon-shot/releases/download/v0.1.0.14/LemonShot-0.1.0.14-macOS.zip");
    CHECK_STR(take(ls_update_url(2, LS_UPDATE_URL_MANIFEST, nullptr)), "http://product.lemonit.cn/lemon-shot/releases/latest.json");
    CHECK_STR(take(ls_update_url(1, LS_UPDATE_URL_SIGNATURE, nullptr)),
              "https://github.com/LemonITCN/lemon-shot/releases/latest/download/latest.json.sig");
    ls_update_info_free(&info);

    // 中文说明、已是最新
    CHECK_EQ(ls_update_parse(kManifest, n, kManifestSig, kManifestPub, "0.1.0.14", "windows-x64", "zh-Hans", &info),
             LS_UPDATE_CURRENT);
    CHECK_STR(info.notes ? info.notes : "", "截图层支持自动更新\n修好了一个问题");
    CHECK_EQ(info.asset_size, 15000000);
    ls_update_info_free(&info);

    // 没有的语言退回中文；没有的平台
    CHECK_EQ(ls_update_parse(kManifest, n, kManifestSig, kManifestPub, "0.1.0.1", "windows-arm64", "ja", &info),
             LS_UPDATE_NO_ASSET);
    CHECK_STR(info.version, "0.1.0.14");
    CHECK_STR(info.notes ? info.notes : "", "截图层支持自动更新\n修好了一个问题");
    ls_update_info_free(&info);

    // 改清单一个字节、用内置公钥（不是这把测试密钥）都验不过
    std::string bad = kManifest;
    bad[bad.find("0.1.0.14")] = '9';
    CHECK_EQ(ls_update_parse(bad.data(), bad.size(), kManifestSig, kManifestPub, "0.1.0.1", "macos", "en", &info),
             LS_UPDATE_BAD_SIGNATURE);
    ls_update_info_free(&info);
    CHECK_EQ(ls_update_parse(kManifest, n, kManifestSig, nullptr, "0.1.0.1", "macos", "en", &info),
             LS_UPDATE_BAD_SIGNATURE);
    ls_update_info_free(&info);
    CHECK_EQ(ls_update_parse(kManifest, n, "", kManifestPub, "0.1.0.1", "macos", "en", &info), LS_UPDATE_BAD_SIGNATURE);
    ls_update_info_free(&info);
    CHECK_EQ(ls_update_source_count(), 3);
}
