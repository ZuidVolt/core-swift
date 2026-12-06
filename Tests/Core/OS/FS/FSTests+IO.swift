// Tests/Core/OS/FS/FSTests+IO.swift

import Core
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif


extension FileDescriptorTests {
    @Test("Hot-path non-throwing tryWrite symmetry with tryRead")
    func testTryWrite() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let payload: [UInt8] = [100, 101, 102]
        withByteSpan(payload) { span in
            let res = fd.tryWrite(from: span)
            switch res {
            case .success(let written):
                #expect(written == 3)
            case .failure(let err):
                Issue.record("Unexpected tryWrite failure: \(err)")
            }
        }
        #expect(try fd.metadata().size == 3)
    }

    @Test("Direct UnsafeRawBufferPointer and UnsafeMutableRawBufferPointer conveniences")
    func testRawBufferPointerOverloads() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let message = "Freestanding Unsafe Raw Pointers"
        let data = Array(message.utf8)

        try data.withUnsafeBytes { rawBuf in
            let n = try fd.write(from: rawBuf)
            #expect(n == data.count)
        }

        _ = try fd.seek(offset: 0)

        var readBuffer = [UInt8](repeating: 0, count: data.count)
        try readBuffer.withUnsafeMutableBytes { rawBuf in
            try fd.readExact(into: rawBuf)
        }
        #expect(readBuffer == data)
    }

    @Test("Hosted Swift array read and write conveniences")
    func testArrayConveniences() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let arrayData: [UInt8] = [42, 43, 44, 45]

        let written = try fd.write(from: arrayData)
        #expect(written == 4)

        _ = try fd.seek(offset: 0)

        var readBack = [UInt8](repeating: 0, count: 4)
        let readCount = try fd.read(into: &readBack)
        #expect(readCount == 4)
        #expect(readBack == arrayData)
    }

    @Test("Fault-tolerant readOutcome and readExactOutcome diagnostics")
    func testOutcomeVariants() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        let data: [UInt8] = [1, 2, 3, 4]
        _ = try fd.write(from: data)
        _ = try fd.seek(offset: 0)

        var readBuf = [UInt8](repeating: 0, count: 4)
        withMutableByteSpan(&readBuf) { span in
            let outcome = fd.readOutcome(into: &span)
            #expect(outcome.isPerfect)
            #expect(outcome.value == 4)
        }
        #expect(readBuf == data)

        // Reading past EOF returns 0 bytes and no faults
        var eofBuf = [UInt8](repeating: 0, count: 4)
        withMutableByteSpan(&eofBuf) { span in
            let outcome = fd.readOutcome(into: &span)
            #expect(outcome.isPerfect)
            #expect(outcome.value == 0)
        }

        // readExactOutcome past EOF preserves 0 bytes and records .unexpectedEOF
        withMutableByteSpan(&eofBuf) { span in
            let exactOutcome = fd.readExactOutcome(into: &span)
            #expect(!exactOutcome.isPerfect)
            #expect(exactOutcome.faults.contains(.unexpectedEOF))
        }
    }

    @Test("Scoped withOpen lifecycle guarantee")
    func testWithOpenScoped() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        try FS.File.withOpen(path: pathStr, flags: [.readWrite, .create]) { fd in
            let data: [UInt8] = [9, 8, 7]
            _ = try fd.write(from: data)
            #expect(try fd.metadata().size == 3)
        }

        // Verify file persisted and was closed
        let checkFd = try FS.File.open(path: pathStr, flags: .readOnly)
        #expect(try checkFd.metadata().size == 3)
    }

    @Test("ReadAll with Allocator: default and system procedural allocators")
    func testReadAllWithAllocator() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let sampleBytes: [UInt8] = (0..<128).map { UInt8($0) }
        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate]
        )
        try fd.writeAll(from: sampleBytes)
        _ = try fd.seek(offset: 0, whence: .start)

        // Read all into owned List<UInt8> using default allocator
        let list1 = try fd.readAll(allocator: .default)
        #expect(list1.count == 128)
        #expect(Array(list1) == sampleBytes)

        // Seek and read again using system procedural allocator
        _ = try fd.seek(offset: 0, whence: .start)
        let list2 = try fd.readAll(allocator: .system)
        #expect(list2.count == 128)
        #expect(Array(list2) == sampleBytes)

        // Test via borrowed file descriptor
        _ = try fd.seek(offset: 0, whence: .start)
        let list3 = try fd.asBorrowed().readAll(allocator: .default)
        #expect(list3.count == 128)
        #expect(Array(list3) == sampleBytes)
    }

    @Test("List<UInt8> I/O overloads: read, readExact, write, writeAll")
    func testListIOOverloads() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate]
        )

        // Write from List<UInt8>
        var writeList = List<UInt8>()
        for b in [10 as UInt8, 20, 30, 40, 50] {
            writeList.append(b)
        }
        let written = try fd.write(from: writeList)
        #expect(written == 5)

        var writeAllList = List<UInt8>()
        for b in [60 as UInt8, 70, 80] {
            writeAllList.append(b)
        }
        try fd.writeAll(from: writeAllList)

        // Seek to beginning
        _ = try fd.seek(offset: 0, whence: .start)

        // Read into List<UInt8> with maxBytes
        var readList = List<UInt8>()
        let nRead = try fd.read(into: &readList, maxBytes: 3)
        #expect(nRead == 3)
        #expect(readList.count == 3)
        #expect(Array(readList) == [10, 20, 30])

        // Read exact into List<UInt8>
        try fd.readExact(into: &readList, count: 5)
        #expect(readList.count == 8)
        #expect(Array(readList) == [10, 20, 30, 40, 50, 60, 70, 80])
    }

    @Test("StaticString and String write overloads")
    func testStringWrites() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate]
        )

        // Write StaticString
        try fd.writeAll(from: "GET / HTTP/1.1\r\n")

        // Write hosted String
        let header = String("Host: localhost\r\n\r\n")
        try fd.writeAll(from: header)

        // Read back all bytes directly as [UInt8]
        _ = try fd.seek(offset: 0, whence: .start)
        let allBytes = try fd.readAll()
        let resultString = String(decoding: allBytes, as: UTF8.self)
        #expect(resultString == "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")

        // Borrowed variant
        _ = try fd.seek(offset: 0, whence: .start)
        let borrowedBytes = try fd.asBorrowed().readAll()
        #expect(borrowedBytes == allBytes)
    }

    @Test("Outcome variants for List<UInt8> and [UInt8]")
    func testCollectionOutcomeVariants() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.open(
            path: pathStr,
            flags: [.readWrite, .create, .truncate]
        )
        let data: [UInt8] = [1, 2, 3, 4, 5]
        try fd.writeAll(from: data)
        _ = try fd.seek(offset: 0, whence: .start)

        // readOutcome into List<UInt8>
        var list = List<UInt8>()
        let outcomeList = fd.readOutcome(into: &list, maxBytes: 3)
        #expect(outcomeList.isPerfect)
        #expect(outcomeList.value == 3)
        #expect(list.count == 3)

        // readOutcome into [UInt8]
        var arr = [UInt8](repeating: 0, count: 2)
        let outcomeArr = fd.readOutcome(into: &arr)
        #expect(outcomeArr.isPerfect)
        #expect(outcomeArr.value == 2)
        #expect(arr == [4, 5])

        // readExact past EOF records fault (.unexpectedEOF)
        var eofArr = [UInt8](repeating: 0, count: 10)
        let eofOutcome = fd.readExactOutcome(into: &eofArr)
        #expect(!eofOutcome.isPerfect)
        #expect(eofOutcome.faults.contains(.unexpectedEOF))
    }

    @Test("FS and BorrowedFS typealiases with static one-shot read/write")
    func testFSStaticOneLiners() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        // Static write of String
        try FS.write(to: pathStr, contents: "{\"status\": \"ok\"}")

        // Static read to String
        let text: String = try FS.readString(from: pathStr)
        #expect(text == "{\"status\": \"ok\"}")

        // Static read to [UInt8]
        let bytes: [UInt8] = try FS.read(from: pathStr)
        #expect(bytes == Array("{\"status\": \"ok\"}".utf8))

        // Static read to List<UInt8>
        let list: List<UInt8> = try FS.File.read(from: pathStr, allocator: .default)
        #expect(Array(list) == Array("{\"status\": \"ok\"}".utf8))

        // BorrowedFS typealias check
        let fd = try FS.open(path: pathStr, flags: .readOnly)
        let borrowed: FS.BorrowedFile = fd.asBorrowed()
        #expect(try borrowed.metadata().size == 16)
    }

    @Test("Fluent FS.Options terminal .open(...) and createNew")
    func testOpenOptionsTerminalOpen() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        // Atomic create-new via fluent builder terminal .open()
        let fd = try FS.Options().read().write().createNew().open(path: pathStr)
        #expect(try fd.position == 0)
        try fd.writeAll(from: "fluent")
        #expect(try fd.position == 6)

        // Attempting createNew again on the same path must fail
        #expect(throws: IO.Error.self) {
            _ = try FS.Options().createNew().open(path: pathStr)
        }
    }

    @Test("Cursor position property matches stream_position / offsetInFile")
    func testPositionProperty() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.open(path: pathStr, flags: [.readWrite, .create])
        #expect(try fd.position == 0)

        try fd.writeAll(from: "0123456789")
        #expect(try fd.position == 10)

        _ = try fd.seek(offset: 4, whence: .start)
        #expect(try fd.position == 4)

        var buf = [UInt8](repeating: 0, count: 2)
        _ = try fd.read(into: &buf)
        #expect(try fd.position == 6)
        #expect(buf == [UInt8(ascii: "4"), UInt8(ascii: "5")])
    }

    @Test("Line-by-line reading: readLine(into:) and readLine() -> String?")
    func testLineReading() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        // Write multi-line text with Unix and Windows newlines
        try FS.write(to: pathStr, contents: "First line\nSecond line\r\nThird line without trailing newline")

        let fd = try FS.open(path: pathStr, flags: .readOnly)
        var reader = fd.buffered()

        // String readLine()
        let line1 = try reader.readLine(strippingNewline: true)
        #expect(line1 == "First line")

        let line2 = try reader.readLine(strippingNewline: true)
        #expect(line2 == "Second line")

        let line3 = try reader.readLine(strippingNewline: true)
        #expect(line3 == "Third line without trailing newline")

        let lineEof = try reader.readLine(strippingNewline: true)
        #expect(lineEof == nil)

        // Reset and test List<UInt8> variant with a fresh buffered reader
        _ = try fd.seek(offset: 0, whence: .start)
        var reader2 = fd.buffered()
        var list1 = List<UInt8>()
        let has1 = try reader2.readLine(into: &list1, strippingNewline: true)
        #expect(has1 == true)
        #expect(String(decoding: Array(list1), as: UTF8.self) == "First line")

        var list2 = List<UInt8>()
        let has2 = try reader2.readLine(into: &list2, strippingNewline: true)
        #expect(has2 == true)
        #expect(String(decoding: Array(list2), as: UTF8.self) == "Second line")

        var list3 = List<UInt8>()
        let has3 = try reader2.readLine(into: &list3, strippingNewline: true)
        #expect(has3 == true)
        #expect(String(decoding: Array(list3), as: UTF8.self) == "Third line without trailing newline")

        var listEof = List<UInt8>()
        let hasEof = try reader2.readLine(into: &listEof, strippingNewline: true)
        #expect(hasEof == false)
        let isEofEmpty = listEof.isEmpty
        #expect(isEofEmpty)
    }

    @Test("Seeking parity: rewind(), seekToEnd(), and seek(toOffset:)")
    func testSeekingParity() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        try fd.writeAll(from: "0123456789")

        // seekToEnd() should return the file length (10)
        let endPos = try fd.seekToEnd()
        #expect(endPos == 10)
        let curPos = try fd.position
        #expect(curPos == 10)

        // rewind() should return to beginning (0)
        let rewoundPos = try fd.rewind()
        #expect(rewoundPos == 0)
        let rewoundCurPos = try fd.position
        #expect(rewoundCurPos == 0)

        // seek(toOffset:) jumps to exact offset
        let midPos = try fd.seek(toOffset: 5)
        #expect(midPos == 5)
        var slice = [UInt8](repeating: 0, count: 5)
        _ = try fd.read(into: &slice)
        #expect(String(decoding: slice, as: UTF8.self) == "56789")
    }

    @Test("StringSpan first-class I/O: write, writeAll, pwrite, and readStringSpan")
    func testStringSpanIntegration() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        // Test FS.Options.open(path: StringSpan) and FS.open(path: StringSpan)
        try pathStr.withStringSpan { pathSpan in
            let fd = try FS.Options().read().write().create().open(path: pathSpan)

            // write(from: StringSpan) and writeAll(from: StringSpan)
            try "Hello, ".withStringSpan { s in
                let n = try fd.write(from: s)
                #expect(n == 7)
            }
            try "World!".withStringSpan { s in
                try fd.writeAll(from: s)
            }

            // pwrite(from: StringSpan, offset:) without moving cursor
            try "Swift!".withStringSpan { s in
                let pw = try fd.pwrite(from: s, offset: 7)
                #expect(pw == 6)
            }

            // Verify content with readStringSpan in an Arena
            var arena = Arena(capacity: 1024)
            defer { arena.reset() }
            _ = try fd.rewind()
            let readText = try fd.readStringSpan(into: &arena) { span in
                span.toString()
            }
            #expect(readText == "Hello, Swift!")
        }

        // Test static FS.write with StringSpan
        let pathStr2 = tempPath()
        defer { cleanup(pathStr2) }
        try pathStr2.withStringSpan { pathSpan in
            try "Static StringSpan payload".withStringSpan { payload in
                try FS.File.write(to: pathSpan, contents: payload)
            }
        }
        let readBack = try FS.readString(from: pathStr2)
        #expect(readBack == "Static StringSpan payload")
    }

    @Test("Positional I/O (pread / pwrite) overloads for List, StaticString, [UInt8], and String")
    func testPositionalIOOverloads() throws {
        let pathStr = tempPath()
        defer { cleanup(pathStr) }

        let fd = try FS.File.create(path: pathStr)
        try fd.writeAll(from: "AAAAABBBBBCCCCCDDDDD")

        // pwrite with StaticString at offset 5
        let nStatic = try fd.pwrite(from: "XXXXX", offset: 5)
        #expect(nStatic == 5)

        // pwrite with List<UInt8> at offset 10
        var listPayload = List<UInt8>()
        listPayload.append(contentsOf: "YYYYY".utf8)
        let nList = try fd.pwrite(from: listPayload, offset: 10)
        #expect(nList == 5)

        // pwrite with String at offset 15
        let nStr = try fd.pwrite(from: "ZZZZZ", offset: 15)
        #expect(nStr == 5)

        // Verify file offset was not altered by pwrite
        let pos = try fd.position
        #expect(pos == 20)

        // pread into List<UInt8>
        var readList = List<UInt8>()
        let nPreadList = try fd.pread(into: &readList, maxBytes: 5, offset: 5)
        #expect(nPreadList == 5)
        #expect(String(decoding: Array(readList), as: UTF8.self) == "XXXXX")

        // pread into [UInt8]
        var readArr = [UInt8](repeating: 0, count: 5)
        let nPreadArr = try fd.pread(into: &readArr, offset: 10)
        #expect(nPreadArr == 5)
        #expect(String(decoding: readArr, as: UTF8.self) == "YYYYY")

        // Entire content check
        let full = try fd.readString()
        #expect(full == "")  // because position is at 20 (EOF)
        try fd.rewind()
        let fullContent = try fd.readString()
        #expect(fullContent == "AAAAAXXXXXYYYYYZZZZZ")
    }

}
