import Foundation
import zlib

/// #301: gzip for the two Apple Health batch routes.
///
/// Sent only while `GET /api/version` lists ``capability`` (server 1.51.0): an
/// older server answers a gzip body with 400. Bodies under ``minimumBytes``
/// stay as they are, their gain is less than the work.
///
/// The transport compresses, nobody else: the outbox keeps plain rows and an
/// `Idempotency-Key` stays what it was, a name of the uncompressed batch. The
/// server compares the bytes as sent, so a resend under one key has to carry
/// the same ones. That holds because the gzip header carries no time and
/// `JSONEncoder.hlBatch` writes its keys in a fixed order.
///
/// A `413` means the body is too large unpacked as well, so it is never
/// answered with a plain resend. A server (or a proxy in front of it) that
/// cannot read the encoding is: see ``refusesEncoding(status:errorCode:)``.
enum BatchBodyGzip {
    /// What the client knows about the host it talks to.
    struct HostState {
        /// The host (or a proxy before it) could not read a gzip batch.
        var isRefused = false
        /// Where ``capability`` is read; a test brings its own.
        var defaults = UserDefaults.standard
    }

    static let capability = "measurements.batch-gzip"
    static let minimumBytes = 16 * 1024
    static let encoding = "gzip"
    static let headerField = "Content-Encoding"

    static let paths: Set<String> = ["/api/measurements/batch", HealthIngestRoute.workoutsBatch]

    static func applies(
        method: HTTPMethod,
        path: String,
        byteCount: Int,
        defaults: UserDefaults = .standard
    ) -> Bool {
        method == .post && byteCount >= minimumBytes && paths.contains(path)
            && KnownServerVersion.hasCapability(capability, defaults: defaults)
    }

    /// `data` as one gzip member, or `nil` when zlib fails or gains nothing.
    static func compressed(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= Int(UInt32.max) else { return nil }
        var stream = z_stream()
        // 15 window bits plus 16: the gzip wrapper, whose header zlib writes
        // without a time and without a name.
        guard deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            15 + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        ) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data(count: Int(deflateBound(&stream, uLong(data.count))))
        let capacity = output.count
        let status = data.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { target in
                // zlib never writes through `next_in`.
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(data.count)
                stream.next_out = target.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(capacity)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, Int(stream.total_out) < data.count else { return nil }
        output.count = Int(stream.total_out)
        return output
    }

    /// Whether an answer says "I could not read this encoding" rather than "I
    /// read the batch and refuse it": `415`, or a `400` without the code the
    /// routes give a batch they did read (`….batch.invalid`,
    /// `….batch.too_large`). Nothing was stored then, so the same batch goes
    /// out once more uncompressed. Never on a `413`.
    static func refusesEncoding(status: Int, errorCode: String?) -> Bool {
        switch status {
        case 415:
            return true
        case 400:
            guard let errorCode, !errorCode.isEmpty else { return true }
            return errorCode.contains("gzip") || errorCode.contains("encoding")
        default:
            return false
        }
    }
}

extension APIClient {
    /// Packs the body of a batch the server takes compressed.
    func compressBatchBody(of urlRequest: inout URLRequest, path: String, method: HTTPMethod) {
        guard !batchGzip.isRefused, let body = urlRequest.httpBody,
              BatchBodyGzip.applies(method: method, path: path, byteCount: body.count, defaults: batchGzip.defaults),
              let packed = BatchBodyGzip.compressed(body) else { return }
        urlRequest.httpBody = packed
        urlRequest.setValue(BatchBodyGzip.encoding, forHTTPHeaderField: BatchBodyGzip.headerField)
    }

    /// `true` when `sent` went out compressed and the answer refuses the
    /// encoding. This client then sends plain bodies until the next start or
    /// another server: a proxy that breaks the encoding breaks every batch,
    /// and a batch it breaks must not end up refused for good.
    func dropsBatchGzip(after response: HTTPURLResponse, _ data: Data, sent: URLRequest) -> Bool {
        // Asked of every compressed request, also of one that was on the wire
        // while another was refused: its batch needs the plain resend as well.
        guard sent.value(forHTTPHeaderField: BatchBodyGzip.headerField) == BatchBodyGzip.encoding,
              BatchBodyGzip.refusesEncoding(status: response.statusCode, errorCode: sharingErrorCode(in: data)) else
        {
            return false
        }
        batchGzip.isRefused = true
        HLLog.api.warning("batch gzip refused by the server, plain bodies from here on")
        return true
    }
}
