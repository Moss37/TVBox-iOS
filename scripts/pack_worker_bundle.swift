#!/usr/bin/env swift
import CryptoKit
import Foundation

// 将明文 tvbox-worker.apk 经 LZMA 压缩 + AES-256-GCM 加密后输出为 spider-engine.dat。
// 格式：[4B Magic "TBWE"][4B Big-Endian 原始压缩前长度][12B Nonce + Ciphertext + 16B GCM Tag]

let args = CommandLine.arguments
let inputPath = args.count > 1 ? args[1] : "TVBox/Resources/tvbox-worker.apk"
let outputPath = args.count > 2 ? args[2] : "TVBox/Resources/spider-engine.dat"

// 32 字节密钥（与 LocalSpiderVMManager.swift 中解包密钥保持一致）
let keyBytes: [UInt8] = [
    0x74, 0x76, 0x62, 0x78, 0x2d, 0x61, 0x72, 0x74,
    0x2d, 0x77, 0x6f, 0x72, 0x6b, 0x65, 0x72, 0x2d,
    0x6b, 0x65, 0x79, 0x2d, 0x32, 0x30, 0x32, 0x36,
    0x2d, 0x61, 0x65, 0x73, 0x32, 0x35, 0x36, 0x21,
]

do {
    let rawData = try Data(contentsOf: URL(fileURLWithPath: inputPath))
    let compressed = try (rawData as NSData).compressed(using: .lzma) as Data
    let key = SymmetricKey(data: Data(keyBytes))
    let sealed = try AES.GCM.seal(compressed, using: key)
    guard let combined = sealed.combined else {
        fputs("错误：AES-GCM combined 输出为空\n", stderr)
        exit(1)
    }

    var out = Data("TBWE".utf8)
    var rawLenBE = UInt32(rawData.count).bigEndian
    out.append(Data(bytes: &rawLenBE, count: 4))
    out.append(combined)

    try out.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
    let ratio = Double(out.count) / Double(max(1, rawData.count)) * 100.0
    print(String(format: "[pack_worker] 完成: %@ (%d B) -> %@ (%d B, %.1f%%)", inputPath, rawData.count, outputPath, out.count, ratio))
} catch {
    fputs("[pack_worker] 失败: \(error)\n", stderr)
    exit(1)
}
