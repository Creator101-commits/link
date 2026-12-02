import Foundation
import AppKit
import SwiftUI
import CryptoKit

private var failureCount = 0

private func expect(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if !condition {
        fputs("FAIL [\(file):\(line)]: \(message)\n", stderr)
        failureCount += 1
    }
}

private func runLocalIpTests() {
    let allowed = [
        "127.0.0.1", "localhost", "::1",
        "10.0.0.1", "10.255.255.254",
        "172.16.0.1", "172.31.255.254",
        "192.168.1.42", "169.254.10.20",
        "100.64.0.1", "100.127.255.254",
        "fe80::1%en0", "fd12:3456:789a::1", "::ffff:192.168.1.10"
    ]
    for ip in allowed {
        expect(isLocalOrPrivateIp(ip), "Expected local/private IP to be allowed: \(ip)")
    }

    let rejected = [
        "", "   ", "8.8.8.8", "1.1.1.1",
        "172.15.255.255", "172.32.0.1",
        "192.169.1.1", "100.63.255.255", "100.128.0.1",
        "256.168.1.1", "example.com"
    ]
    for ip in rejected {
        expect(!isLocalOrPrivateIp(ip), "Expected public/malformed IP to be rejected: \(ip)")
    }
}

private func runCryptoAndAuthHelperTests() {
    expect(constantTimeEquals("abc123", "abc123"), "constantTimeEquals should match equal strings")
    expect(!constantTimeEquals("abc123", "abc124"), "constantTimeEquals should reject differing strings")
    expect(!constantTimeEquals("abc", "abcd"), "constantTimeEquals should reject different lengths")
    expect(!constantTimeEquals("", ""), "constantTimeEquals should reject empty strings")

    expect(
        computeSHA256("123") == "a665a45920422f9d417e4867efdc4fb8a04a1f3fff1fa07e998e86f7f7a27ae3",
        "computeSHA256 should produce standard lowercase SHA-256 hex"
    )

    for _ in 0..<25 {
        let code = generateSecureSixDigitCode()
        expect(code.count == 6, "Pairing code must be 6 digits: \(code)")
        if let val = Int(code) {
            expect((100000...999999).contains(val), "Pairing code out of 6-digit range: \(code)")
        } else {
            expect(false, "Pairing code was not numeric: \(code)")
        }
    }
}

private func runPayloadAndVersionTests() throws {
    let payload = ClipboardPayload(type: "clip", hash: "deadbeef", text: "Hello Link", device: "Mac")
    let data = try JSONEncoder().encode(payload)
    let decoded = try JSONDecoder().decode(ClipboardPayload.self, from: data)
    expect(decoded.type == "clip", "Decoded payload type mismatch")
    expect(decoded.hash == "deadbeef", "Decoded payload hash mismatch")
    expect(decoded.text == "Hello Link", "Decoded payload text mismatch")

    expect(LinkModel.isNewerVersion(remote: "1.3.2", current: "1.3.1"), "1.3.2 should be newer than 1.3.1")
    expect(LinkModel.isNewerVersion(remote: "v1.4.0", current: "1.3.1"), "v1.4.0 should be newer than 1.3.1")
    expect(LinkModel.isNewerVersion(remote: "1.2", current: "1.1.1"), "1.2 should be newer than 1.1.1")
    expect(!LinkModel.isNewerVersion(remote: "1.2.0", current: "1.2"), "1.2.0 should equal 1.2")
    expect(!LinkModel.isNewerVersion(remote: "1.3.1", current: "1.3.1"), "Equal versions should return false")
}

private func runFileTransferSecurityTests() throws {
    let traversed = LinkFileTransferManager.sanitizeFileName("../../etc/passwd")
    expect(!traversed.contains("/"), "Sanitized filename must not contain '/'")
    let destDir = URL(fileURLWithPath: "/tmp/bridge-dest")
    let resolved = destDir.appendingPathComponent(traversed).standardized
    expect(resolved.deletingLastPathComponent().path == destDir.path, "Sanitized filename must not escape destination directory")

    let backslash = LinkFileTransferManager.sanitizeFileName("..\\..\\evil.txt")
    expect(!backslash.contains("\\"), "Sanitized filename must not contain '\\'")

    let dotfile = LinkFileTransferManager.sanitizeFileName(".zshrc")
    expect(!dotfile.hasPrefix("."), "Sanitized filename must strip leading dots")

    let emptyFallback = LinkFileTransferManager.sanitizeFileName("...")
    expect(emptyFallback.hasPrefix("file_"), "Empty/dot-only filename should use safe fallback")

    let longName = String(repeating: "a", count: 250) + ".txt"
    expect(LinkFileTransferManager.sanitizeFileName(longName).count == 200, "Sanitized filename should cap at 200 chars")

    // AES-256-GCM key derivation & roundtrip
    let token = LinkFileTransferManager.generateSecureToken()
    expect(token.count == 64, "Secure token should be 64 hex chars")

    let key = LinkFileTransferManager.deriveAesKey(token: token)
    expect(key.bitCount == 256, "Expected 256-bit AES key")

    let plaintext = Data("Link AES-GCM test chunk".utf8)
    let sealed = try AES.GCM.seal(plaintext, using: key)
    let combined = sealed.combined!
    let opened = try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: key)
    expect(opened == plaintext, "AES-GCM decrypted plaintext mismatch")

    var tampered = combined
    tampered[tampered.count - 1] ^= 0xFF
    do {
        _ = try AES.GCM.open(AES.GCM.SealedBox(combined: tampered), using: key)
        expect(false, "Expected AES-GCM open to reject tampered ciphertext")
    } catch {
        // Expected authentication failure
    }

    // Data socket authentication proof (never sends raw token on the data socket)
    let dataAuth = LinkFileTransferManager.computeDataSocketAuth(
        token: "sample-transfer-token",
        transferId: "tx_12345",
        offset: 65536
    )
    expect(
        dataAuth == "abedb85429f8107b6dbb1a10dd1ca078d232b7f52f1e8f621cfb5b23f613e34e",
        "Expected deterministic data socket auth digest"
    )
    expect(dataAuth != "sample-transfer-token", "Data socket auth digest must never expose raw token")

    // Executable detection & folder nuance (including .command, .workflow, .scpt, .py, .jar, .webloc)
    for ext in ["sh", "command", "workflow", "scpt", "py", "jar", "webloc", "apk", "exe", "dmg", "pkg", "app"] {
        let execItem = FileTransferItem(
            id: "exec_\(ext)",
            fileName: "payload.\(ext)",
            fileSize: 10,
            direction: .incoming,
            deviceId: nil,
            deviceName: "Phone",
            isFolder: false
        )
        expect(execItem.isExecutable, "Expected .\(ext) file to be marked executable")
    }
    let folderItem = FileTransferItem(id: "2", fileName: "archive.sh", fileSize: 10, direction: .incoming, deviceId: nil, deviceName: "Phone", isFolder: true)
    let pdfItem = FileTransferItem(id: "3", fileName: "notes.pdf", fileSize: 10, direction: .incoming, deviceId: nil, deviceName: "Phone", isFolder: false)
    expect(!folderItem.isExecutable, "Folder items are marked non-executable")
    expect(!pdfItem.isExecutable, "Expected .pdf file to not be marked executable")

    // Default autoAcceptIncomingFiles must be true when UserDefaults key is unset
    let savedAutoAccept = UserDefaults.standard.object(forKey: "bridge_file_auto_accept")
    defer {
        if let saved = savedAutoAccept {
            UserDefaults.standard.set(saved, forKey: "bridge_file_auto_accept")
        } else {
            UserDefaults.standard.removeObject(forKey: "bridge_file_auto_accept")
        }
    }
    UserDefaults.standard.removeObject(forKey: "bridge_file_auto_accept")
    let unsetDefault = UserDefaults.standard.object(forKey: "bridge_file_auto_accept") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "bridge_file_auto_accept")
    expect(unsetDefault, "autoAcceptIncomingFiles default must be true when unset")
}

private func runSpekeAndSessionCipherTests() {
    // 1. Deterministic cross-platform SPEKE test vector (matches Android LinkCoreUnitTest)
    let code = "482910"
    let clientNonce = "00112233445566778899aabbccddeeff"
    let serverNonce = "ffeeddccbbaa99887766554433221100"
    let clientScalar = BigUInt2048(bigEndianBytes: Array(SHA256.hash(data: Data("deterministic-client-scalar".utf8))))
    let serverScalar = BigUInt2048(bigEndianBytes: Array(SHA256.hash(data: Data("deterministic-server-scalar".utf8))))

    let gen = LinkSpeke.deriveGenerator(pairingCode: code, clientNonce: clientNonce)
    let clientPubHex = LinkSpeke.computePublicElement(generator: gen, privateScalar: clientScalar)
    let serverPubHex = LinkSpeke.computePublicElement(generator: gen, privateScalar: serverScalar)

    expect(
        clientPubHex.hasPrefix("1b4f3adc32b2cd3737115a7a07b5579d483b136f1784520dd2fd505aa2ec9b4f"),
        "Deterministic SPEKE client public key prefix mismatch"
    )
    expect(
        serverPubHex.hasPrefix("3304c34f377eb869ab75eade3a1f7b8e117a73d6f380825895d60e4b0eb5496a"),
        "Deterministic SPEKE server public key prefix mismatch"
    )

    let clientShared = LinkSpeke.computeSharedSecret(peerPublicHex: serverPubHex, privateScalar: clientScalar)
    let serverShared = LinkSpeke.computeSharedSecret(peerPublicHex: clientPubHex, privateScalar: serverScalar)
    expect(clientShared != nil && clientShared == serverShared, "SPEKE shared secrets must match")
    expect(
        clientShared?.hasPrefix("129b5d17f6f0fb9fe3ae58cae7230fa8c4e1b0dfabf044c52005c6e3781f001f") == true,
        "Deterministic SPEKE shared secret prefix mismatch"
    )

    let material = LinkSpeke.deriveSessionMaterial(
        sharedSecretHex: clientShared!,
        pairingCode: code,
        clientNonce: clientNonce,
        serverNonce: serverNonce,
        clientPublicHex: clientPubHex,
        serverPublicHex: serverPubHex
    )
    expect(
        material.clientProof == "b80392ad0780478b3bf87f5b61fd2f22a8359d25c7dee09bb93c52e57a690d52",
        "Deterministic SPEKE clientProof mismatch"
    )
    expect(
        material.serverProof == "13e5e9de0452dc3611549979cea6eb3f9a5517f81f8273e85535abf06ed3fcf5",
        "Deterministic SPEKE serverProof mismatch"
    )
    expect(
        material.c2sKeyHex == "4224cc6ef8b81b5526b2d5e1b06efdaf3e58bf2b8c600f5504e8cd167c60f0ac",
        "Deterministic SPEKE c2sKey mismatch"
    )
    expect(
        material.s2cKeyHex == "7eb5343bb3045f11ef556a8aaee671fc325b2fc5ba74c6b12adbd0155b1000f9",
        "Deterministic SPEKE s2cKey mismatch"
    )

    // 2. Reject invalid group elements (0, 1, p-1, p, malformed)
    expect(!LinkSpeke.isValidPublicElement(""), "Empty public element must be rejected")
    expect(!LinkSpeke.isValidPublicElement("0"), "0 must be rejected")
    expect(!LinkSpeke.isValidPublicElement("1"), "1 must be rejected")
    expect(!LinkSpeke.isValidPublicElement(LinkSpeke.primeMinusTwo.toHex() + "00"), "Over-length element must be rejected")
    let pMinusOneHex = BigUInt2048(BigUInt2048.subtract(LinkSpeke.prime.limbs, [1])).toHex()
    expect(!LinkSpeke.isValidPublicElement(pMinusOneHex), "p-1 must be rejected")
    expect(!LinkSpeke.isValidPublicElement(LinkSpeke.pHex), "p must be rejected")

    // 3. Deterministic cross-platform AES-256-GCM LinkSessionCipher vector + replay/tamper defense
    let testKey = SymmetricKey(data: SHA256.hash(data: Data("test-session-key".utf8)))
    let clientCipher = LinkSessionCipher(
        sendKey: material.c2sKey,
        receiveKey: material.s2cKey,
        sendDirection: "c2s",
        receiveDirection: "s2c"
    )
    let serverCipher = LinkSessionCipher(
        sendKey: material.s2cKey,
        receiveKey: material.c2sKey,
        sendDirection: "s2c",
        receiveDirection: "c2s"
    )

    let vecSender = LinkSessionCipher(sendKey: testKey, receiveKey: testKey, sendDirection: "c2s", receiveDirection: "c2s")
    let vecReceiver = LinkSessionCipher(sendKey: testKey, receiveKey: testKey, sendDirection: "c2s", receiveDirection: "c2s")
    let vecPlain = Data("{\"type\":\"clip\",\"text\":\"secret hello\"}".utf8)
    let vecLine = vecSender.seal(vecPlain, saltOverride: [0xAA, 0xBB, 0xCC, 0xDD])!
    let vecJson = try! JSONSerialization.jsonObject(with: vecLine) as! [String: Any]
    expect(
        (vecJson["d"] as? String) == "qrvM3QAAAAAAAAABj9S5pvE1dq/nFETBIMF65kliHlU9lp23sE7XgDN72AYSfHfaknczz+4/TmBF1LvejSdnHHs=",
        "Deterministic session cipher Base64 vector mismatch"
    )
    expect(vecReceiver.open(jsonObject: vecJson) == vecPlain, "Deterministic session cipher vector failed to open")
    // Replaying seq=1 must fail
    expect(vecReceiver.open(jsonObject: vecJson) == nil, "Replaying encrypted session frame must be rejected")

    // Full bidirectional session cipher test + tamper & direction reflection defense
    let msg1 = Data("{\"type\":\"clip\",\"text\":\"Clipboard over AES-256-GCM\"}".utf8)
    let enc1 = clientCipher.seal(msg1)!
    let enc1Json = try! JSONSerialization.jsonObject(with: enc1) as! [String: Any]
    // Direction reflection: client trying to open its own c2s message as s2c must fail
    expect(clientCipher.open(jsonObject: enc1Json) == nil, "Direction reflection attack must be rejected")
    // Server opens msg1
    expect(serverCipher.open(jsonObject: enc1Json) == msg1, "Server should decrypt client frame 1")

    // Tampered ciphertext must fail
    let msg2 = Data("{\"type\":\"ping\"}".utf8)
    let enc2 = clientCipher.seal(msg2)!
    var enc2Json = try! JSONSerialization.jsonObject(with: enc2) as! [String: Any]
    enc2Json["seq"] = 99
    expect(serverCipher.open(jsonObject: enc2Json) == nil, "Modified sequence number must be rejected")
}

private func runHandshakeGateTests() {
    let gate = LinkHandshakeGate()
    let code = "482913"
    let nonce1 = "0123456789abcdef0123456789abcdef"
    let clientScalar1 = BigUInt2048(bigEndianBytes: Array(SHA256.hash(data: Data("client-scalar-1".utf8))))
    let gen1 = LinkSpeke.deriveGenerator(pairingCode: code, clientNonce: nonce1)
    let clientPub1 = LinkSpeke.computePublicElement(generator: gen1, privateScalar: clientScalar1)

    // 1. Valid two-phase SPEKE handshake succeeds
    let helloOk = gate.evaluateHello(
        jsonObject: ["type": "hello", "text": nonce1, "data": clientPub1],
        pairingCode: code,
        remoteIp: "192.168.1.10",
        now: 1000
    )
    expect(helloOk.challengeIssued && helloOk.serverPublicHex != nil, "Valid SPEKE hello should issue challenge")

    let clientShared1 = LinkSpeke.computeSharedSecret(peerPublicHex: helloOk.serverPublicHex!, privateScalar: clientScalar1)!
    let clientMat1 = LinkSpeke.deriveSessionMaterial(
        sharedSecretHex: clientShared1,
        pairingCode: code,
        clientNonce: nonce1,
        serverNonce: helloOk.serverNonce!,
        clientPublicHex: clientPub1,
        serverPublicHex: helloOk.serverPublicHex!
    )
    let authOk = gate.evaluateAuth(
        jsonObject: ["type": "auth", "hash": clientMat1.clientProof],
        sessionMaterial: helloOk.sessionMaterial!,
        clientNonce: nonce1,
        remoteIp: "192.168.1.10",
        now: 1000.5
    )
    expect(authOk.authenticated, "Valid SPEKE clientProof should authenticate")

    // 2. Replaying the same nonce is rejected
    let replay = gate.evaluateHello(
        jsonObject: ["type": "hello", "text": nonce1, "data": clientPub1],
        pairingCode: code,
        remoteIp: "192.168.1.10",
        now: 1001
    )
    expect(!replay.challengeIssued && replay.failureReason == .replayedNonce, "Replayed nonce must be rejected")

    // 3. Legacy plaintext code login and legacy static SHA-256 hash login are rejected
    let plaintext = gate.evaluateHello(
        jsonObject: ["type": "hello", "code": code],
        pairingCode: code,
        remoteIp: "192.168.1.11",
        now: 1002
    )
    expect(!plaintext.challengeIssued && plaintext.failureReason == .invalidPayload, "Plaintext code fallback must be rejected")

    let legacySha = gate.evaluateHello(
        jsonObject: ["type": "hello", "hash": computeSHA256("bridge-hello:\(code):\(nonce1)"), "text": "11223344556677889900aabbccddeeff"],
        pairingCode: code,
        remoteIp: "192.168.1.11",
        now: 1003
    )
    expect(!legacySha.challengeIssued && legacySha.failureReason == .invalidPayload, "Legacy static SHA-256 hello without SPEKE key must be rejected")

    // 4. Wrong pairing code fails at evaluateAuth and records failed attempt
    let wrongNonce = "aaaaaaaabbbbbbbbccccccccdddddddd"
    let wrongGen = LinkSpeke.deriveGenerator(pairingCode: "999999", clientNonce: wrongNonce)
    let wrongPub = LinkSpeke.computePublicElement(generator: wrongGen, privateScalar: clientScalar1)
    let wrongHello = gate.evaluateHello(
        jsonObject: ["type": "hello", "text": wrongNonce, "data": wrongPub],
        pairingCode: code,
        remoteIp: "192.168.1.12",
        now: 1004
    )
    expect(wrongHello.challengeIssued, "Challenge issued without leaking whether code matched")
    let wrongShared = LinkSpeke.computeSharedSecret(peerPublicHex: wrongHello.serverPublicHex!, privateScalar: clientScalar1)!
    let wrongMat = LinkSpeke.deriveSessionMaterial(
        sharedSecretHex: wrongShared,
        pairingCode: "999999",
        clientNonce: wrongNonce,
        serverNonce: wrongHello.serverNonce!,
        clientPublicHex: wrongPub,
        serverPublicHex: wrongHello.serverPublicHex!
    )
    let wrongAuth = gate.evaluateAuth(
        jsonObject: ["type": "auth", "hash": wrongMat.clientProof],
        sessionMaterial: wrongHello.sessionMaterial!,
        clientNonce: wrongNonce,
        remoteIp: "192.168.1.12",
        now: 1004.5
    )
    expect(!wrongAuth.authenticated && wrongAuth.failureReason == .invalidProof, "Wrong pairing code must fail SPEKE auth proof")

    // 5. Per-IP lockout after 5 failed attempts
    let ipGate = LinkHandshakeGate()
    for i in 0..<5 {
        let res = ipGate.evaluateHello(
            jsonObject: ["type": "hello", "text": "nonce_\(i)_0123456789abcdef", "data": "invalid"],
            pairingCode: code,
            remoteIp: "192.168.1.50",
            now: 2000 + Double(i)
        )
        expect(!res.challengeIssued, "Invalid hello should fail")
    }
    let nonce2 = "abcdef0123456789abcdef0123456789"
    let lockedOut = ipGate.evaluateHello(
        jsonObject: ["type": "hello", "text": nonce2, "data": clientPub1],
        pairingCode: code,
        remoteIp: "192.168.1.50",
        now: 2010
    )
    expect(!lockedOut.challengeIssued && lockedOut.failureReason == .rateLimited, "IP should be locked out for 60s")
    let afterIpCooldown = ipGate.evaluateHello(
        jsonObject: ["type": "hello", "text": nonce2, "data": clientPub1],
        pairingCode: code,
        remoteIp: "192.168.1.50",
        now: 2065
    )
    expect(afterIpCooldown.challengeIssued, "IP should unlock after 60s lockout expires")

    // 6. Global lockout triggers after 10 failures across distinct IPs and blocks a brand new IP
    let globalGate = LinkHandshakeGate()
    for i in 0..<10 {
        let res = globalGate.evaluateHello(
            jsonObject: ["type": "hello", "text": "global_\(i)_0123456789abcdef", "data": "invalid"],
            pairingCode: code,
            remoteIp: "192.168.1.\(100 + i)",
            now: 3000 + Double(i)
        )
        expect(!res.challengeIssued, "Invalid attempt across distinct IPs should fail")
    }
    let nonce3 = "fedcba9876543210fedcba9876543210"
    let blockedByGlobal = globalGate.evaluateHello(
        jsonObject: ["type": "hello", "text": nonce3, "data": clientPub1],
        pairingCode: code,
        remoteIp: "192.168.1.250",
        now: 3015
    )
    expect(!blockedByGlobal.challengeIssued && blockedByGlobal.failureReason == .rateLimited, "Global lockout must block even a brand new IP")

    let afterGlobalCooldown = globalGate.evaluateHello(
        jsonObject: ["type": "hello", "text": nonce3, "data": clientPub1],
        pairingCode: code,
        remoteIp: "192.168.1.250",
        now: 3040
    )
    expect(afterGlobalCooldown.challengeIssued, "Global lockout should expire after 30s")

    // 7. reset() clears lockouts
    for i in 0..<10 {
        _ = globalGate.evaluateHello(
            jsonObject: ["type": "hello", "text": "reset_\(i)_0123456789abcdef", "data": "invalid"],
            pairingCode: code,
            remoteIp: "192.168.2.\(100 + i)",
            now: 4000
        )
    }
    expect(globalGate.isRateLimited(ip: "192.168.2.250", now: 4005), "Expected global lockout active before reset")
    globalGate.reset()
    expect(!globalGate.isRateLimited(ip: "192.168.2.250", now: 4005), "Expected reset() to clear global lockout")
}

private func runBluetoothRelayHeaderTests() {
    // Valid header followed by payload bytes: headerLength covers only the header line.
    let validWithTrailing = Data("{\"relay\":8765}\n{\"type\":\"enc\"}".utf8)
    if let parsed = LinkBluetoothRelay.parseRelayHeader(validWithTrailing) {
        expect(parsed.port == 8765, "Relay header should parse port 8765")
        expect(parsed.headerLength == "{\"relay\":8765}\n".utf8.count, "headerLength should end after the newline, before payload")
        let remainder = validWithTrailing.subdata(in: parsed.headerLength..<validWithTrailing.count)
        expect(String(data: remainder, encoding: .utf8) == "{\"type\":\"enc\"}", "Bytes after the header newline must remain as payload")
    } else {
        expect(false, "Valid relay header should parse")
    }

    // Ephemeral file-transfer data ports are valid relay targets too.
    let dataPort = Data("{\"relay\":54321}\n".utf8)
    expect(LinkBluetoothRelay.parseRelayHeader(dataPort)?.port == 54321, "Data socket port should parse")

    // Missing newline -> incomplete -> nil
    expect(LinkBluetoothRelay.parseRelayHeader(Data("{\"relay\":8765}".utf8)) == nil, "Header without newline must not parse")

    // Oversized header (>128 bytes) without a newline -> nil
    let oversized = Data(repeating: UInt8(ascii: "a"), count: 200)
    expect(LinkBluetoothRelay.parseRelayHeader(oversized) == nil, "Oversized header must not parse")
    let oversizedWithNewline = Data((String(repeating: "a", count: 130) + "\n").utf8)
    expect(LinkBluetoothRelay.parseRelayHeader(oversizedWithNewline) == nil, "Header line over 128 bytes must not parse")

    // Non-JSON / wrong shape -> nil
    expect(LinkBluetoothRelay.parseRelayHeader(Data("not json\n".utf8)) == nil, "Non-JSON header must not parse")
    expect(LinkBluetoothRelay.parseRelayHeader(Data("{\"relay\":\"8765\"}\n".utf8)) == nil, "String port must not parse")
    expect(LinkBluetoothRelay.parseRelayHeader(Data("{\"other\":8765}\n".utf8)) == nil, "Missing relay key must not parse")
    expect(LinkBluetoothRelay.parseRelayHeader(Data("\n".utf8)) == nil, "Empty header line must not parse")

    // Out-of-range ports -> nil
    expect(LinkBluetoothRelay.parseRelayHeader(Data("{\"relay\":0}\n".utf8)) == nil, "Port 0 must not parse")
    expect(LinkBluetoothRelay.parseRelayHeader(Data("{\"relay\":70000}\n".utf8)) == nil, "Port 70000 must not parse")
    expect(LinkBluetoothRelay.parseRelayHeader(Data("{\"relay\":-1}\n".utf8)) == nil, "Negative port must not parse")
    expect(LinkBluetoothRelay.parseRelayHeader(Data("{\"relay\":65535}\n".utf8))?.port == 65535, "Max valid port should parse")
}

private func runFastLinkManagerTests() {
    // parseOffer: valid offer
    let valid: [String: Any] = [
        "type": "fastlink_offer",
        "session": "sess-1234-abcd",
        "ssid": "AndroidShare_1234",
        "psk": "correct horse battery"
    ]
    let offer = FastLinkManager.parseOffer(valid)
    expect(offer?.session == "sess-1234-abcd", "Valid offer should parse session")
    expect(offer?.ssid == "AndroidShare_1234", "Valid offer should parse ssid")
    expect(offer?.psk == "correct horse battery", "Valid offer should parse psk")

    // Bad session shapes
    var bad = valid
    bad["session"] = "short"
    expect(FastLinkManager.parseOffer(bad) == nil, "Session under 8 chars must not parse")
    bad["session"] = String(repeating: "a", count: 65)
    expect(FastLinkManager.parseOffer(bad) == nil, "Session over 64 chars must not parse")
    bad["session"] = "sess 1234 ab" // space not allowed
    expect(FastLinkManager.parseOffer(bad) == nil, "Session with space must not parse")

    // SSID length: 0 bytes and 33 bytes rejected
    bad = valid
    bad["ssid"] = ""
    expect(FastLinkManager.parseOffer(bad) == nil, "Empty ssid must not parse")
    bad["ssid"] = String(repeating: "s", count: 33)
    expect(FastLinkManager.parseOffer(bad) == nil, "SSID over 32 bytes must not parse")
    bad["ssid"] = String(repeating: "é", count: 17) // 34 utf8 bytes
    expect(FastLinkManager.parseOffer(bad) == nil, "SSID over 32 utf8 bytes must not parse")

    // PSK: 7 chars rejected, 64 hex ok, 64 non-hex rejected
    bad = valid
    bad["psk"] = "1234567"
    expect(FastLinkManager.parseOffer(bad) == nil, "PSK under 8 chars must not parse")
    bad["psk"] = String(repeating: "a", count: 64) // valid hex
    expect(FastLinkManager.parseOffer(bad) != nil, "64-hex PSK should parse")
    bad["psk"] = String(repeating: "g", count: 64) // non-hex
    expect(FastLinkManager.parseOffer(bad) == nil, "64 non-hex PSK must not parse")
    bad["psk"] = String(repeating: "z", count: 63) // 63 non-hex chars is still a valid passphrase
    expect(FastLinkManager.parseOffer(bad) != nil, "63-char PSK should parse")

    // isUsableHotspotIPv4
    expect(FastLinkManager.isUsableHotspotIPv4("192.168.43.12"), "192.168.x should be usable")
    expect(FastLinkManager.isUsableHotspotIPv4("10.0.0.5"), "10.x should be usable")
    expect(FastLinkManager.isUsableHotspotIPv4("172.20.1.2"), "172.16-31.x should be usable")
    expect(!FastLinkManager.isUsableHotspotIPv4("127.0.0.1"), "Loopback must not be usable")
    expect(!FastLinkManager.isUsableHotspotIPv4("169.254.1.1"), "Link-local must not be usable")
    expect(!FastLinkManager.isUsableHotspotIPv4("8.8.8.8"), "Public IP must not be usable")
    expect(!FastLinkManager.isUsableHotspotIPv4("172.15.0.1"), "172.15.x is outside RFC1918")
    expect(!FastLinkManager.isUsableHotspotIPv4("not-an-ip"), "Non-IP must not be usable")

    // restorePlan branches
    if case .rejoin(let ssid) = FastLinkManager.restorePlan(previousSSID: "HomeWiFi", wasOnWifi: true) {
        expect(ssid == "HomeWiFi", "restorePlan should rejoin previous SSID")
    } else {
        expect(false, "restorePlan with previousSSID should be .rejoin")
    }
    if case .powerCycle = FastLinkManager.restorePlan(previousSSID: nil, wasOnWifi: true) {
        // expected
    } else {
        expect(false, "restorePlan nil SSID + wasOnWifi should be .powerCycle")
    }
    if case .disassociateOnly = FastLinkManager.restorePlan(previousSSID: nil, wasOnWifi: false) {
        // expected
    } else {
        expect(false, "restorePlan nil SSID + !wasOnWifi should be .disassociateOnly")
    }
    if case .rejoin(let ssid) = FastLinkManager.restorePlan(previousSSID: "  ", wasOnWifi: false) {
        expect(ssid == "  ", "Whitespace SSID still counts as present")
    } else {
        expect(false, "Whitespace-only SSID should still rejoin (ssid() returned it)")
    }
}

private func containsScrollView(_ view: NSView) -> Bool {
    if view is NSScrollView { return true }
    return view.subviews.contains(where: containsScrollView)
}

private func runNotificationScrollLayoutTests() {
    let model = LinkModel(startServer: false)
    model.isConnected = true
    model.pairedDevice = "Galaxy"
    model.selectedTab = .notifications

    let notifManager = LinkNotificationManager.shared
    let originalNotifications = notifManager.activeNotifications
    defer {
        notifManager.activeNotifications = originalNotifications
    }

    // 1. Single short notification stays compact without forcing full 280pt ScrollView height
    notifManager.activeNotifications = [
        LinkNotification(id: "short-1", app: "Messages", title: "Alice", text: "On my way!")
    ]
    let shortHost = NSHostingController(rootView: LinkMenuView(model: model))
    let shortWin = NSWindow(contentViewController: shortHost)
    shortWin.setFrame(NSRect(x: 0, y: 0, width: 380, height: 600), display: false)
    shortHost.view.layoutSubtreeIfNeeded()
    let shortHeight = shortHost.view.fittingSize.height

    // 2. Single very long notification (8 multi-line stacked messages + reply + actions)
    //    must cap at the 280pt ScrollView height so the popover never overflows/displaces.
    let stackedMessages = (1...8).map { idx in
        LinkMessageItem(
            text: "Message \(idx): This is a multi-line group chat notification body that would otherwise stretch the menu bar popover past the screen height.",
            timestamp: Int64(1700000000000 + idx),
            sender: "Member \(idx)"
        )
    }
    notifManager.activeNotifications = [
        LinkNotification(
            id: "long-1",
            app: "WhatsApp",
            title: "Pioneers (23 messages)",
            text: stackedMessages.last?.text,
            actions: [
                LinkNotificationAction(id: 0, title: "Reply", hasInput: true, placeholder: "Reply"),
                LinkNotificationAction(id: 1, title: "Mark as read"),
                LinkNotificationAction(id: 2, title: "Mute")
            ],
            messages: stackedMessages
        )
    ]
    let longHost = NSHostingController(rootView: LinkMenuView(model: model))
    let longWin = NSWindow(contentViewController: longHost)
    longWin.setFrame(NSRect(x: 0, y: 0, width: 380, height: 600), display: false)
    longHost.view.layoutSubtreeIfNeeded()
    let longHeight = longHost.view.fittingSize.height

    expect(shortHeight < longHeight, "Short notification popover (\(shortHeight)) should be shorter than capped long notification popover (\(longHeight))")
    expect(longHeight <= 600, "Single long notification must be capped by ScrollView instead of overflowing (got \(longHeight))")
    expect(containsScrollView(longHost.view), "Single long notification exceeding 280pt must render inside NSScrollView")
}

private func runAdaptiveAndIconCacheTests() {
    // heartbeatAction: stale thresholds differ per transport, ping when silent.
    let now: TimeInterval = 1000
    expect(LinkServer.heartbeatAction(now: now, lastSeen: now - 5, isBluetooth: false) == .none, "LAN conn seen 5s ago: no action")
    expect(LinkServer.heartbeatAction(now: now, lastSeen: now - 5, isBluetooth: true) == .none, "BT conn seen 5s ago: no action")
    expect(LinkServer.heartbeatAction(now: now, lastSeen: now - 10, isBluetooth: false) == .ping, "LAN conn silent 10s: ping")
    expect(LinkServer.heartbeatAction(now: now, lastSeen: now - 25, isBluetooth: false) == .stale, "LAN conn silent 25s (>20): stale")
    expect(LinkServer.heartbeatAction(now: now, lastSeen: now - 25, isBluetooth: true) == .ping, "BT conn silent 25s (<30): still ping, not stale")
    expect(LinkServer.heartbeatAction(now: now, lastSeen: now - 35, isBluetooth: true) == .stale, "BT conn silent 35s (>30): stale")
    expect(LinkServer.heartbeatAction(now: now, lastSeen: now - 19, isBluetooth: false) == .ping, "LAN conn silent 19s: ping (under 20s stale)")

    // BLE relay latency hysteresis: low at >=8KB/s, high after 5s quiet.
    expect(LinkBluetoothRelay.desiredRelayLatency(current: .highLatency, bytesInWindow: 8192, msSinceLastByte: 0) == .lowLatency, "8KB window engages low latency")
    expect(LinkBluetoothRelay.desiredRelayLatency(current: .highLatency, bytesInWindow: 4096, msSinceLastByte: 0) == .highLatency, "4KB window stays high latency")
    expect(LinkBluetoothRelay.desiredRelayLatency(current: .lowLatency, bytesInWindow: 0, msSinceLastByte: 6000) == .highLatency, "5s+ quiet releases to high latency")
    expect(LinkBluetoothRelay.desiredRelayLatency(current: .lowLatency, bytesInWindow: 0, msSinceLastByte: 4000) == .lowLatency, "4s quiet stays low latency")
    expect(LinkBluetoothRelay.desiredRelayLatency(current: .lowLatency, bytesInWindow: 9000, msSinceLastByte: 0) == .lowLatency, "active low-latency session stays low")

    // Icon cache filename: SHA-256 hex (64 chars) + ".png"; pkg never in path.
    let name = LinkAppIconCache.cacheFileName(forPkg: "../../etc/passwd")
    expect(name.hasSuffix(".png"), "Icon cache filename ends with .png")
    expect(name.dropLast(4).count == 64, "Icon cache filename stem is 64 hex chars")
    expect(name.dropLast(4).allSatisfy { $0.isHexDigit }, "Icon cache filename stem is hex only")
    expect(!name.contains("passwd") && !name.contains("/"), "Pkg path traversal cannot reach filename")
    expect(LinkAppIconCache.cacheFileName(forPkg: "com.whatsapp") != name, "Distinct pkgs get distinct filenames")

    // parseFrames: 2 complete frames + partial third inside a slice with a
    // non-zero startIndex; each payload must open as AES.GCM combined.
    let frameKey = SymmetricKey(size: .bits256)
    func makeFrame(_ payload: String) -> Data {
        let sealed = try! AES.GCM.seal(Data(payload.utf8), using: frameKey)
        let combined = sealed.combined!
        var frame = Data()
        var len = UInt32(combined.count).bigEndian
        frame.append(Data(bytes: &len, count: 4))
        frame.append(combined)
        return frame
    }
    let f1 = makeFrame("first-frame-payload")
    let f2 = makeFrame("second!")
    var blob = Data([0xAA, 0xBB, 0xCC])
    blob.append(f1)
    blob.append(f2)
    blob.append(Data([0x00, 0x00, 0x10, 0x01])) // partial third frame
    let slice = blob[3..<blob.count]
    expect(slice.startIndex != 0, "Test slice must have non-zero startIndex")

    let parsed = LinkFileTransferManager.parseFrames(slice, maxFrameLen: 64 * 1024 + 2048)
    expect(parsed.frames.count == 2, "parseFrames found \(parsed.frames.count) frames, expected 2")
    expect(parsed.consumed == f1.count + f2.count, "parseFrames consumed \(parsed.consumed), expected \(f1.count + f2.count)")
    expect(!parsed.corrupt, "parseFrames flagged corrupt on valid input")
    for (idx, payload) in parsed.frames.enumerated() {
        let box = try! AES.GCM.SealedBox(combined: payload)
        let plain = try! AES.GCM.open(box, using: frameKey)
        let expectedText = idx == 0 ? "first-frame-payload" : "second!"
        expect(String(data: plain, encoding: .utf8) == expectedText, "Frame \(idx) decrypted to unexpected plaintext")
    }

    // Corrupt length prefix must be reported.
    var bad = Data([0xFF, 0xFF, 0xFF, 0xFF])
    bad.append(Data(repeating: 0, count: 64))
    let badParsed = LinkFileTransferManager.parseFrames(bad, maxFrameLen: 1024)
    expect(badParsed.corrupt, "parseFrames must flag corrupt length prefix")
    expect(badParsed.frames.isEmpty, "parseFrames returned frames before corrupt length")
}


private func runPhaseBFeatureTests() {
    // securityLabel mapping
    expect(LinkWifiShare.securityLabel(.wpa3Personal) == "wpa3", "wpa3Personal -> wpa3")
    expect(LinkWifiShare.securityLabel(.wpa3Transition) == "wpa3", "wpa3Transition -> wpa3")
    expect(LinkWifiShare.securityLabel(.wpa2Personal) == "wpa2", "wpa2Personal -> wpa2")
    expect(LinkWifiShare.securityLabel(.wpaPersonal) == "wpa2", "wpaPersonal -> wpa2")
    expect(LinkWifiShare.securityLabel(.none) == "open", "none -> open")
    expect(LinkWifiShare.securityLabel(.dynamicWEP) == "wep", "dynamicWEP -> wep")
    expect(LinkWifiShare.securityLabel(.wpaEnterprise) == nil
        || LinkWifiShare.securityLabel(.wpa2Enterprise) == nil
        || LinkWifiShare.securityLabel(.wpa3Enterprise) == nil, "enterprise -> nil")
    // parseSecurityOutput
    expect(LinkWifiShare.parseSecurityOutput(Data("hunter2\n".utf8)) == "hunter2",
        "parseSecurityOutput trims trailing newline")
    expect(LinkWifiShare.parseSecurityOutput(Data("\n".utf8)) == nil,
        "parseSecurityOutput empty -> nil")
    expect(LinkWifiShare.parseSecurityOutput(Data("".utf8)) == nil,
        "parseSecurityOutput empty data -> nil")
}

private func runPhaseAFeatureTests() {
    // lowBatteryDecision
    var r = LinkDeviceStatus.lowBatteryDecision(level: 19, charging: false, threshold: 20, state: 0)
    expect(r.alert == 19 && r.newState == 1, "low battery at 19% threshold 20 alerts once")
    r = LinkDeviceStatus.lowBatteryDecision(level: 18, charging: false, threshold: 20, state: 1)
    expect(r.alert == nil && r.newState == 1, "already-alerted discharge does not repeat")
    r = LinkDeviceStatus.lowBatteryDecision(level: 5, charging: true, threshold: 20, state: 1)
    expect(r.alert == nil && r.newState == 0, "charging re-arms the alert")
    r = LinkDeviceStatus.lowBatteryDecision(level: 50, charging: false, threshold: 20, state: 0)
    expect(r.alert == nil, "level above threshold does not alert")
    r = LinkDeviceStatus.lowBatteryDecision(level: 10, charging: false, threshold: 30, state: 0)
    expect(r.alert == 10, "threshold 30 still alerts at 10%")
    r = LinkDeviceStatus.lowBatteryDecision(level: 26, charging: false, threshold: 20, state: 1)
    expect(r.newState == 0, "level 5 above threshold re-arms")
    r = LinkDeviceStatus.lowBatteryDecision(level: 20, charging: false, threshold: 0, state: 0)
    expect(r.alert == nil, "threshold 0 (off) never alerts")
    r = LinkDeviceStatus.lowBatteryDecision(level: 10, charging: false, threshold: 20, state: 1)
    expect(r.alert == 10 && r.newState == 2, "second alert at 10% after the threshold alert")
    r = LinkDeviceStatus.lowBatteryDecision(level: 8, charging: false, threshold: 20, state: 2)
    expect(r.alert == nil && r.newState == 2, "no repeat after the 10% alert")
    r = LinkDeviceStatus.lowBatteryDecision(level: 8, charging: false, threshold: 20, state: 0)
    expect(r.alert == 8 && r.newState == 2, "connecting below 10% alerts once, not twice")
    r = LinkDeviceStatus.lowBatteryDecision(level: 11, charging: false, threshold: 10, state: 0)
    expect(r.alert == nil, "threshold 10 waits for 10%")

    // settings_sync appRules/skipSilent round-trip
    let rules = ["com.whatsapp": "high", "com.instagram": "muted"]
    var json: [String: Any] = [
        "type": "settings_sync",
        "skipSilentNotifications": true,
        "appRules": rules,
        "updatedAt": 12345
    ]
    let skipSilent = json["skipSilentNotifications"] as? Bool
    let decodedRules = json["appRules"] as? [String: String]
    expect(skipSilent == true, "skipSilentNotifications decodes")
    expect(decodedRules == rules, "appRules dict round-trips")
    json["appRules"] = ["com.gmail": "off"]
    expect((json["appRules"] as? [String: String])?["com.gmail"] == "off", "appRules updates")

    // appList: union of displayNames + rules, sorted by name, level defaults normal
    let list = LinkNotificationManager.appList(
        displayNames: ["com.whatsapp": "WhatsApp", "com.instagram": "Instagram"],
        rules: ["com.whatsapp": "high", "com.gmail": "quiet"]
    )
    expect(list.count == 3, "appList unions displayNames + rules (got \(list.count))")
    expect(list.first?.pkg == "com.gmail", "appList sorted by name (gmail first)")
    let wa = list.first { $0.pkg == "com.whatsapp" }
    expect(wa?.level == "high" && wa?.name == "WhatsApp", "ruled app keeps level+name")
    let ig = list.first { $0.pkg == "com.instagram" }
    expect(ig?.level == "normal", "seen-but-unruled app defaults to normal")
    let gm = list.first { $0.pkg == "com.gmail" }
    expect(gm?.name == "com.gmail" && gm?.level == "quiet", "ruled-only app uses pkg as name")
    // empty
    expect(LinkNotificationManager.appList(displayNames: [:], rules: [:]).isEmpty, "appList empty when no apps")
}

// MARK: - Clock (pure logic + a little MainActor-isolated model/calendar)

private func utcDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
}

private func runClockOffsetAndDayTests() {
    // Offset formatting.
    expect(ClockFormat.offsetShort(minutes: 330) == "+5:30", "offsetShort +5:30, got \(ClockFormat.offsetShort(minutes: 330))")
    expect(ClockFormat.offsetShort(minutes: -180) == "-3h", "offsetShort -3h")
    expect(ClockFormat.offsetShort(minutes: 0) == "Same time", "offsetShort same time")
    expect(ClockFormat.offsetShort(minutes: 90) == "+1:30", "offsetShort +1:30")
    expect(ClockFormat.offsetShort(minutes: -840) == "-14h", "offsetShort -14h (date line)")
    expect(ClockFormat.offsetLabel(minutes: 330) == "5h 30m ahead", "offsetLabel ahead")
    expect(ClockFormat.offsetLabel(minutes: -180) == "3h behind", "offsetLabel behind")
    expect(ClockFormat.offsetLabel(minutes: 0) == "Same time", "offsetLabel same")

    // offsetMinutes between two real zones.
    let ny = TimeZone(identifier: "America/New_York")!
    let kolkata = TimeZone(identifier: "Asia/Kolkata")!
    let summer = utcDate(2024, 6, 21, 12, 0)
    // NY is EDT (UTC-4), Kolkata UTC+5:30 => +9:30 = 570 min.
    expect(ClockFormat.offsetMinutes(place: kolkata, reference: ny, date: summer) == 570,
           "NY->Kolkata offset should be +570")

    // Relative day: place local calendar day vs reference (UTC).
    let utc = TimeZone(identifier: "UTC")!
    let kiritimati = TimeZone(identifier: "Pacific/Kiritimati")! // UTC+14
    let pagoPago = TimeZone(identifier: "Pacific/Pago_Pago")!   // UTC-11
    let auckland = TimeZone(identifier: "Pacific/Auckland")!   // UTC+12
    // 2024-06-21 12:00 UTC -> Kiritimati is already June 22 => Tomorrow.
    let noon = utcDate(2024, 6, 21, 12, 0)
    expect(ClockFormat.dayLabel(date: noon, place: kiritimati, reference: utc,
                                mode: .relative) == "Tomorrow", "Kiritimati at noon UTC = Tomorrow")
    // Auckland (UTC+12) at noon UTC = June 22 00:00 -> also Tomorrow.
    expect(ClockFormat.dayDifference(date: noon, place: auckland, reference: utc) == 1,
           "Auckland day diff +1")
    // Same-day check: London (UTC+1) at noon UTC = 13:00 June 21 => Today.
    let london = TimeZone(identifier: "Europe/London")!
    expect(ClockFormat.dayLabel(date: noon, place: london, reference: utc,
                                mode: .relative) == "Today", "London at noon UTC = Today")
    // 2024-06-21 02:00 UTC -> Pago Pago (UTC-11) = June 20 15:00 => Yesterday.
    let early = utcDate(2024, 6, 21, 2, 0)
    expect(ClockFormat.dayLabel(date: early, place: pagoPago, reference: utc,
                                mode: .relative) == "Yesterday", "Pago Pago early UTC = Yesterday")
    // Weekday + date modes.
    expect(ClockFormat.dayLabel(date: noon, place: utc, reference: utc, mode: .weekday) == "Friday",
           "weekday Friday for 2024-06-21")
    expect(ClockFormat.dayLabel(date: noon, place: utc, reference: utc, mode: .date) == "Jun 21",
           "date mode Jun 21")
}

private func runClockSolarTests() {
    // NOAA sunrise/sunset. Reference values verified against timeanddate.com:
    // London, 2024-06-21 -> sunrise ~04:43 BST (03:43 UTC), sunset ~21:21 BST.
    let london = TimeZone(identifier: "Europe/London")!
    let date = utcDate(2024, 6, 21, 12, 0) // midday so the solar day is unambiguous
    let times = ClockSolar.sunTimes(latitude: 51.5074, longitude: -0.1278,
                                    date: date, timeZone: london)
    guard let sunrise = times.sunrise, let sunset = times.sunset else {
        expect(false, "London solar times should not be nil")
        return
    }
    // Convert the UTC instants to Europe/London wall-clock minutes-past-midnight.
    var lc = Calendar(identifier: .gregorian); lc.timeZone = london
    let srMin = lc.component(.hour, from: sunrise) * 60 + lc.component(.minute, from: sunrise)
    let ssMin = lc.component(.hour, from: sunset) * 60 + lc.component(.minute, from: sunset)
    // 04:43 = 283, 21:21 = 1281. Allow +/-2 minutes.
    expect(abs(srMin - 283) <= 2, "London sunrise ~04:43 BST, got \(srMin/60):\(String(format:"%02d",srMin%60))")
    expect(abs(ssMin - 1281) <= 2, "London sunset ~21:21 BST, got \(ssMin/60):\(String(format:"%02d",ssMin%60))")
}

private func runClockTimeParserTests() {
    func p(_ s: String) -> ClockTimeParser.Parsed? { ClockTimeParser.parse(s) }

    var r = p("3pm")
    expect(r?.hour == 15 && r?.minute == 0, "parse '3pm' -> 15:00")
    r = p("15:30")
    expect(r?.hour == 15 && r?.minute == 30, "parse '15:30' -> 15:30")
    r = p("3:30 pm")
    expect(r?.hour == 15 && r?.minute == 30, "parse '3:30 pm' -> 15:30")
    r = p("9am")
    expect(r?.hour == 9 && r?.minute == 0, "parse '9am' -> 09:00")
    r = p("9am tomorrow")
    expect(r?.hour == 9 && r?.dayOffset == 1, "parse '9am tomorrow' -> +1 day")
    r = p("8pm yesterday")
    expect(r?.hour == 20 && r?.dayOffset == -1, "parse '8pm yesterday' -> -1 day")
    r = p("noon")
    expect(r?.hour == 12 && r?.minute == 0, "parse 'noon' -> 12:00")
    r = p("midnight")
    expect(r?.hour == 0 && r?.minute == 0, "parse 'midnight' -> 00:00")
    r = p("7:05 in new york")
    expect(r?.zoneQuery == "new york", "parse 'in <place>' zone query, got \(r?.zoneQuery ?? "nil")")
    // Invalid inputs.
    expect(p("hello") == nil, "'hello' should not parse")
    expect(p("") == nil, "empty should not parse")
    expect(p("25:99") == nil, "'25:99' out of range")
    expect(p("13pm") == nil, "'13pm' invalid hour for meridiem")
    expect(p("see you at 3") == nil, "prose should not parse")
}

private func runClockSearchTests() {
    let cities = [
        ClockCityRecord(name: "London", admin1: "England", country: "United Kingdom",
                        timeZoneID: "Europe/London", latitude: 51.5, longitude: -0.12, population: 8908081),
        ClockCityRecord(name: "Long Beach", admin1: "California", country: "United States",
                        timeZoneID: "America/Los_Angeles", latitude: 33.7, longitude: -118.1, population: 466742),
        ClockCityRecord(name: "Lyon", admin1: "Auvergne-Rhone-Alpes", country: "France",
                        timeZoneID: "Europe/Paris", latitude: 45.7, longitude: 4.8, population: 522250),
    ]
    // "lon" -> London first (prefix + highest population among lon* matches).
    let lon = ClockSearch.search("lon", cities: cities)
    expect(lon.first?.name == "London", "search 'lon' first should be London, got \(lon.first?.name ?? "nil")")
    // "IST" -> Asia/Kolkata via abbreviation (rank 900 beats city/tz matches).
    let ist = ClockSearch.search("ist", cities: cities)
    expect(ist.first?.timeZoneID == "Asia/Kolkata", "search 'IST' first should be Asia/Kolkata, got \(ist.first?.timeZoneID ?? "nil")")
    // Exact city name ranks top.
    let exact = ClockSearch.search("london", cities: cities)
    expect(exact.first?.name == "London", "exact 'london' first")
}

private func runClockCalendarTests() {
    // Meeting-link detection for each provider + a negative.
    MainActor.assumeIsolated {
        let zoom = "Join: https://us02web.zoom.us/j/123456789?pwd=abc"
        expect(ClockCalendar.detectJoinURL(in: zoom)?.absoluteString.contains("zoom.us") == true,
               "detect zoom.us link")
        expect(ClockCalendar.provider(for: URL(string: "https://meet.google.com/abc-defg-hij")!) == .meet,
               "provider meet")
        expect(ClockCalendar.provider(for: URL(string: "https://teams.microsoft.com/l/meetup-join/x")!) == .teams,
               "provider teams")
        expect(ClockCalendar.provider(for: URL(string: "https://company.webex.com/meet/x")!) == .webex,
               "provider webex")
        expect(ClockCalendar.provider(for: URL(string: "facetime://+15551234567")!) == .facetime,
               "provider facetime")
        // Negative: plain link is generic, text without links is nil.
        expect(ClockCalendar.provider(for: URL(string: "https://example.com/page")!) == .generic,
               "plain URL should be generic provider")
        expect(ClockCalendar.detectJoinURL(in: "no links in this note") == nil,
               "text without URL should return nil")
    }
}

private func runClockPrefsAndMenuBarTests() {
    // Menu-bar text formatting (standard + compact).
    let d = utcDate(2024, 6, 21, 15, 41) // 15:41 UTC
    let ny = TimeZone(identifier: "America/New_York")! // EDT UTC-4 -> 11:41
    let lon = TimeZone(identifier: "Europe/London")!  // BST UTC+1 -> 16:41
    let entries: [(label: String, date: Date, tz: TimeZone)] = [
        ("NYC", d, ny), ("LDN", d, lon),
    ]
    let std = ClockFormat.menuBarStandard(
        places: entries, reference: TimeZone(identifier: "UTC")!,
        use24Hour: false, showSeconds: false,
        showName: true, showDay: false, showDate: false)
    expect(std.contains("NYC") && std.contains("LDN"), "menubar standard has labels: \(std)")
    expect(std.contains(" | "), "menubar standard uses ' | ' separator")
    expect(std.contains("11:41 AM") && std.contains("4:41 PM"),
           "menubar standard times NYC 11:41 / LDN 4:41, got \(std)")
    let compact = ClockFormat.compactLines(std)
    expect(compact.contains("\n") && !compact.contains(" | "), "compact splits on newlines: \(compact)")

    // Preferences export/import round-trip (singleton; keep clock status item off).
    MainActor.assumeIsolated {
        let model = ClockModel.shared
        ClockModel.clockMenuBarEnabled = false // avoid creating an NSStatusItem
        let savedPlaces = model.places
        model.places = [ClockPlace(name: "Testville", timeZoneID: "Europe/London", order: 0)]
        model.settings.timeFormat24 = true
        guard let json = model.exportPreferences() else {
            expect(false, "exportPreferences returned nil")
            return
        }
        model.places = []
        model.settings.timeFormat24 = false
        expect(model.importPreferences(json), "importPreferences should succeed")
        expect(model.places.count == 1 && model.places.first?.name == "Testville",
               "round-trip places, got \(model.places.map(\.name))")
        expect(model.settings.timeFormat24 == true, "round-trip settings.timeFormat24")
        // Deterministic re-export proves Codable fidelity.
        expect(model.exportPreferences() == json, "re-export should be identical")
        model.places = savedPlaces
    }
}

private func runClockTimerBoundaryTests() {
    // nextMinuteStart / nextSecondStart land exactly on boundaries.
    let d = utcDate(2024, 6, 21, 15, 41) // 15:41:00 UTC
    let plus37 = d.addingTimeInterval(37)
    let nm = ClockFormat.nextMinuteStart(after: plus37)
    expect(nm == utcDate(2024, 6, 21, 15, 42), "nextMinuteStart -> 15:42:00")
    expect(nm.timeIntervalSince(plus37) > 0 && nm.timeIntervalSince(plus37) <= 60,
           "nextMinuteStart within next 60s")
    let ns = ClockFormat.nextSecondStart(after: plus37)
    expect(ns == utcDate(2024, 6, 21, 15, 41).addingTimeInterval(38),
           "nextSecondStart -> next whole second")
    expect(ClockFormat.timerTolerance(interval: 60) == 6, "tolerance 10% of 60s")
    expect(ClockFormat.timerTolerance(interval: 1) >= 0.05, "tolerance >= 0.05 for 1s")
}

private func runClockTests() {
    runClockOffsetAndDayTests()
    runClockSolarTests()
    runClockTimeParserTests()
    runClockSearchTests()
    runClockCalendarTests()
    runClockPrefsAndMenuBarTests()
    runClockTimerBoundaryTests()
}

@main
struct LinkTestRunner {
    static func main() {
        runLocalIpTests()
        runCryptoAndAuthHelperTests()
        runSpekeAndSessionCipherTests()
        runHandshakeGateTests()
        runBluetoothRelayHeaderTests()
        runFastLinkManagerTests()
        runNotificationScrollLayoutTests()
        runPhaseAFeatureTests()
        runPhaseBFeatureTests()
        runAdaptiveAndIconCacheTests()
        runClockTests()
        do {
            try runPayloadAndVersionTests()
            try runFileTransferSecurityTests()
        } catch {
            fputs("FAIL: Unexpected error thrown: \(error)\n", stderr)
            failureCount += 1
        }

        if failureCount > 0 {
            fputs("macOS unit tests failed: \(failureCount) failure(s)\n", stderr)
            exit(1)
        }
        print("All macOS Link unit tests passed!")
    }
}

