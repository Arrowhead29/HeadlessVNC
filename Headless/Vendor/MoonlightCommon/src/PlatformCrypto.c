// PlatformCrypto for Apple platforms, used by Headless instead of the OpenSSL / PSA backends.
//
// AES-CBC, AES-ECB, SHA-256 and random data come from CommonCrypto. AES-GCM, which CommonCrypto
// doesn't offer publicly, comes from CryptoKit through two small Swift functions
// (HLAesGcmSeal / HLAesGcmOpen in GameStreamCrypto.swift). The replay-window logic is unchanged
// from moonlight-common-c's PlatformCrypto.c. Certificate and key functions are only used by
// Pairing.c, which Headless doesn't build (it does its own pairing), so they report failure.
//
// Based on moonlight-common-c (GPLv3); see LICENSE.txt in this folder.

#include "Limelight-internal.h"

#include <CommonCrypto/CommonCryptor.h>
#include <CommonCrypto/CommonDigest.h>
#include <stdlib.h>
#include <string.h>

bool HLAesGcmSeal(const unsigned char* key, int keyLength,
                  const unsigned char* iv, int ivLength,
                  const unsigned char* input, int inputLength,
                  unsigned char* output,
                  unsigned char* tag, int tagLength);
bool HLAesGcmOpen(const unsigned char* key, int keyLength,
                  const unsigned char* iv, int ivLength,
                  const unsigned char* input, int inputLength,
                  unsigned char* output,
                  const unsigned char* tag, int tagLength);

typedef struct _HL_CIPHER {
    CCCryptorRef cryptor;
} HL_CIPHER;

static HL_CIPHER* cipherOf(PPLT_CRYPTO_CONTEXT ctx) {
    return (HL_CIPHER*)(void*)ctx->ctx;
}

static int addPkcs7PaddingInPlace(unsigned char* plaintext, int plaintextLen) {
    int paddedLength = ROUND_TO_PKCS7_PADDED_LEN(plaintextLen);
    unsigned char paddingByte = (unsigned char)(16 - (plaintextLen % 16));

    memset(&plaintext[plaintextLen], paddingByte, paddedLength - plaintextLen);

    return paddedLength;
}

// OpenSSL's CBC mode pads with PKCS#7 unless the caller pads by hand (CIPHER_FLAG_PAD_TO_BLOCK_SIZE),
// so the CommonCrypto cryptor is created to match on first use.
static bool cbcCrypt(PPLT_CRYPTO_CONTEXT ctx, CCOperation op, int flags,
                     unsigned char* key, int keyLength, unsigned char* iv,
                     unsigned char* inputData, int inputDataLength,
                     unsigned char* outputData, int* outputDataLength) {
    HL_CIPHER* cipher = cipherOf(ctx);

    if (!ctx->initialized) {
        CCOptions options = (flags & CIPHER_FLAG_PAD_TO_BLOCK_SIZE) ? 0 : kCCOptionPKCS7Padding;
        if (CCCryptorCreate(op, kCCAlgorithmAES, options, key, (size_t)keyLength, iv, &cipher->cryptor) != kCCSuccess) {
            return false;
        }
        ctx->initialized = true;
    }
    else if (flags & CIPHER_FLAG_RESET_IV) {
        if (CCCryptorReset(cipher->cryptor, iv) != kCCSuccess) {
            return false;
        }
    }

    if (op == kCCEncrypt && (flags & CIPHER_FLAG_PAD_TO_BLOCK_SIZE)) {
        inputDataLength = addPkcs7PaddingInPlace(inputData, inputDataLength);
    }

    bool finish = (flags & CIPHER_FLAG_FINISH) != 0;
    size_t capacity = CCCryptorGetOutputLength(cipher->cryptor, (size_t)inputDataLength, finish);
    size_t moved = 0;
    if (CCCryptorUpdate(cipher->cryptor, inputData, (size_t)inputDataLength, outputData, capacity, &moved) != kCCSuccess) {
        return false;
    }
    *outputDataLength = (int)moved;

    if (finish) {
        size_t finalMoved = 0;
        if (CCCryptorFinal(cipher->cryptor, outputData + moved, capacity - moved, &finalMoved) != kCCSuccess) {
            return false;
        }
        *outputDataLength += (int)finalMoved;
    }

    return true;
}

bool PltEncryptMessage(PPLT_CRYPTO_CONTEXT ctx, int algorithm, int flags,
                       unsigned char* key, int keyLength,
                       unsigned char* iv, int ivLength,
                       unsigned char* tag, int tagLength,
                       unsigned char* inputData, int inputDataLength,
                       unsigned char* outputData, int* outputDataLength) {
    if (algorithm == ALGORITHM_AES_GCM) {
        LC_ASSERT(tag != NULL);
        LC_ASSERT(tagLength > 0);
        if (!HLAesGcmSeal(key, keyLength, iv, ivLength, inputData, inputDataLength, outputData, tag, tagLength)) {
            return false;
        }
        *outputDataLength = inputDataLength;
        ctx->initialized = true;
        return true;
    }
    else if (algorithm == ALGORITHM_AES_CBC) {
        LC_ASSERT(tag == NULL);
        LC_ASSERT(tagLength == 0);
        return cbcCrypt(ctx, kCCEncrypt, flags, key, keyLength, iv,
                        inputData, inputDataLength, outputData, outputDataLength);
    }

    LC_ASSERT(false);
    return false;
}

static bool isReplayedMessage(PPLT_CRYPTO_CONTEXT ctx, int algorithm, int flags, unsigned char replayWindowIndex, unsigned int sequenceNumber) {
    if (algorithm == ALGORITHM_AES_CBC || (flags & CIPHER_FLAG_NO_REPLAY_CHECK)) {
        return false;
    }

    if (replayWindowIndex >= ctx->replayWindowCount) {
        LC_ASSERT(false);
        return true;
    }

    PREPLAY_WINDOW window = &ctx->replayWindows[replayWindowIndex];
    if (!window->decryptedAuthedMessage) {
        return false;
    }

    uint32_t diff = sequenceNumber - window->lastDecryptedAuthedSeqNum;
    if (diff > 0 && diff < 0x80000000) {
        // Newer sequence number
        return false;
    }

    if (diff == 0) {
        // Duplicate of highest received sequence number
        return true;
    }

    // Packet is older than lastDecryptedAuthedSeqNum
    uint32_t offset = window->lastDecryptedAuthedSeqNum - sequenceNumber;
    if (offset >= REPLAY_WINDOW_SIZE) {
        return true;
    }

    int wordIndex = (int)(offset / 64);
    int bitIndex = (int)(offset % 64);
    return (window->replayWindow[wordIndex] & ((uint64_t)1 << bitIndex)) != 0;
}

static void shiftReplayWindow(PREPLAY_WINDOW window, uint32_t shift) {
    if (shift >= REPLAY_WINDOW_SIZE) {
        memset(window->replayWindow, 0, sizeof(window->replayWindow));
        window->replayWindow[0] = 1;
        return;
    }

    int wordShift = (int)(shift / 64);
    int bitShift = (int)(shift % 64);

    for (int i = REPLAY_WINDOW_WORDS - 1; i >= 0; i--) {
        uint64_t val = 0;
        if (i >= wordShift) {
            val = window->replayWindow[i - wordShift] << bitShift;
            if (bitShift > 0 && i > wordShift) {
                val |= window->replayWindow[i - wordShift - 1] >> (64 - bitShift);
            }
        }
        window->replayWindow[i] = val;
    }

    window->replayWindow[0] |= 1;
}

static void recordSuccessfulAuthenticatedDecryption(PPLT_CRYPTO_CONTEXT ctx, int flags, unsigned char replayWindowIndex, unsigned int sequenceNumber) {
    if (flags & CIPHER_FLAG_NO_REPLAY_CHECK) {
        return;
    }

    if (replayWindowIndex >= ctx->replayWindowCount) {
        LC_ASSERT(false);
        return;
    }

    PREPLAY_WINDOW window = &ctx->replayWindows[replayWindowIndex];
    if (!window->decryptedAuthedMessage) {
        window->decryptedAuthedMessage = true;
        window->lastDecryptedAuthedSeqNum = sequenceNumber;
        memset(window->replayWindow, 0, sizeof(window->replayWindow));
        window->replayWindow[0] = 1;
        return;
    }

    uint32_t diff = sequenceNumber - window->lastDecryptedAuthedSeqNum;
    if (diff > 0 && diff < 0x80000000) {
        shiftReplayWindow(window, diff);
        window->lastDecryptedAuthedSeqNum = sequenceNumber;
    }
    else if (diff >= 0x80000000) {
        uint32_t offset = window->lastDecryptedAuthedSeqNum - sequenceNumber;
        LC_ASSERT(offset < REPLAY_WINDOW_SIZE);
        int wordIndex = (int)(offset / 64);
        int bitIndex = (int)(offset % 64);
        window->replayWindow[wordIndex] |= ((uint64_t)1 << bitIndex);
    }
}

bool PltDecryptMessage(PPLT_CRYPTO_CONTEXT ctx, int algorithm, int flags,
                       unsigned char replayWindowIndex,
                       unsigned int sequenceNumber,
                       unsigned char* key, int keyLength,
                       unsigned char* iv, int ivLength,
                       unsigned char* tag, int tagLength,
                       unsigned char* inputData, int inputDataLength,
                       unsigned char* outputData, int* outputDataLength) {
    if (isReplayedMessage(ctx, algorithm, flags, replayWindowIndex, sequenceNumber)) {
        return false;
    }

    if (algorithm == ALGORITHM_AES_GCM) {
        LC_ASSERT(tag != NULL);
        LC_ASSERT(tagLength > 0);
        if (!HLAesGcmOpen(key, keyLength, iv, ivLength, inputData, inputDataLength, outputData, tag, tagLength)) {
            return false;
        }
        *outputDataLength = inputDataLength;
        ctx->initialized = true;
        recordSuccessfulAuthenticatedDecryption(ctx, flags, replayWindowIndex, sequenceNumber);
        return true;
    }
    else if (algorithm == ALGORITHM_AES_CBC) {
        LC_ASSERT(tag == NULL);
        LC_ASSERT(tagLength == 0);
        return cbcCrypt(ctx, kCCDecrypt, flags, key, keyLength, iv,
                        inputData, inputDataLength, outputData, outputDataLength);
    }

    LC_ASSERT(false);
    return false;
}

PPLT_CRYPTO_CONTEXT PltCreateCryptoContext(unsigned char replayWindowCount) {
    PPLT_CRYPTO_CONTEXT ctx = calloc(1, sizeof(*ctx) + (replayWindowCount * sizeof(REPLAY_WINDOW)));
    if (!ctx) {
        return NULL;
    }
    ctx->replayWindowCount = replayWindowCount;

    HL_CIPHER* cipher = calloc(1, sizeof(HL_CIPHER));
    if (!cipher) {
        free(ctx);
        return NULL;
    }
    ctx->ctx = (EVP_CIPHER_CTX*)(void*)cipher;
    return ctx;
}

void PltDestroyCryptoContext(PPLT_CRYPTO_CONTEXT ctx) {
    if (!ctx) {
        return;
    }
    HL_CIPHER* cipher = cipherOf(ctx);
    if (cipher) {
        if (cipher->cryptor) {
            CCCryptorRelease(cipher->cryptor);
        }
        free(cipher);
    }
    free(ctx);
}

bool PltGenerateRandomData(unsigned char* data, int length) {
    if (length == 0) {
        return true;
    }
    if (data == NULL || length < 0) {
        return false;
    }
    arc4random_buf(data, (size_t)length);
    return true;
}

void PltSecureZero(void* ptr, size_t len) {
    if (ptr == NULL || len == 0) {
        return;
    }
    memset_s(ptr, len, 0, len);
}

bool PltHashData(int algorithm, const unsigned char* inputData, size_t inputDataLength,
                 unsigned char* outputHash, size_t* outputHashLength) {
    if (algorithm != HASH_ALGORITHM_SHA256 || *outputHashLength < CC_SHA256_DIGEST_LENGTH) {
        return false;
    }
    CC_SHA256(inputData, (CC_LONG)inputDataLength, outputHash);
    *outputHashLength = CC_SHA256_DIGEST_LENGTH;
    return true;
}

static bool aesEcb(CCOperation op, const unsigned char* key, int keyLength,
                   const unsigned char* inputData, size_t inputDataLength,
                   unsigned char* outputData, size_t* outputDataLength) {
    size_t moved = 0;
    if (CCCrypt(op, kCCAlgorithmAES, kCCOptionECBMode, key, (size_t)keyLength, NULL,
                inputData, inputDataLength, outputData, *outputDataLength, &moved) != kCCSuccess) {
        return false;
    }
    *outputDataLength = moved;
    return true;
}

bool PltEncryptAesEcb(const unsigned char* key, int keyLength,
                      const unsigned char* inputData, size_t inputDataLength,
                      unsigned char* outputData, size_t* outputDataLength) {
    return aesEcb(kCCEncrypt, key, keyLength, inputData, inputDataLength, outputData, outputDataLength);
}

bool PltDecryptAesEcb(const unsigned char* key, int keyLength,
                      const unsigned char* inputData, size_t inputDataLength,
                      unsigned char* outputData, size_t* outputDataLength) {
    return aesEcb(kCCDecrypt, key, keyLength, inputData, inputDataLength, outputData, outputDataLength);
}

// Certificates and private keys are only used by Pairing.c, which Headless doesn't build.
PPLT_CERT PltParsePemCertificate(const char* certPem, size_t certPemLength) {
    (void)certPem; (void)certPemLength;
    return NULL;
}

void PltFreeCertificate(PPLT_CERT cert) {
    (void)cert;
}

bool PltGetCertSignature(PPLT_CERT cert, unsigned char** signature, size_t* signatureLength) {
    (void)cert; (void)signature; (void)signatureLength;
    return false;
}

PPLT_PRIVATE_KEY PltParsePemPrivateKey(const char* keyPem, size_t keyPemLength) {
    (void)keyPem; (void)keyPemLength;
    return NULL;
}

void PltFreePrivateKey(PPLT_PRIVATE_KEY key) {
    (void)key;
}

bool PltSignData(PPLT_PRIVATE_KEY key, const unsigned char* data, size_t dataLength,
                 unsigned char** signature, size_t* signatureLength) {
    (void)key; (void)data; (void)dataLength; (void)signature; (void)signatureLength;
    return false;
}

bool PltVerifySignature(PPLT_CERT cert, const unsigned char* data, size_t dataLength,
                        const unsigned char* signature, size_t signatureLength) {
    (void)cert; (void)data; (void)dataLength; (void)signature; (void)signatureLength;
    return false;
}
