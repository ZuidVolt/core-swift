// Sources/Core/OS/IO/Backend+Unconfigured.swift

#if !(CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))))
    @usableFromInline
    internal func unconfiguredOpen(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: CInt,
        _: UInt32
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredUnlink(_: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?) -> CInt {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredMkdir(_: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?, _: UInt32) -> CInt {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredRmdir(_: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?) -> CInt {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredListDirOpen(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?
    ) -> UnsafeMutableRawPointer? {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredListDirNext(
        _: UnsafeMutableRawPointer?,
        _: UnsafeMutableRawPointer?,
        _: UnsafeMutablePointer<CChar>?,
        _: Int
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredListDirClose(
        _: UnsafeMutableRawPointer?,
        _: UnsafeMutableRawPointer?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredGetcwd(_: UnsafeMutableRawPointer?, _: UnsafeMutableRawPointer?, _: Int) -> Int32 {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredTerminalWidth(_: UnsafeMutableRawPointer?) -> Int32 {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredIsTerminal(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredRealpath(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafeMutableRawPointer?,
        _: Int
    ) -> Int32 {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredRename(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafePointer<CChar>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredOpenAt(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafePointer<CChar>?,
        _: CInt,
        _: UInt32
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredClose(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredRead(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeMutableRawPointer?,
        _: Int
    ) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredWrite(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeRawPointer?,
        _: Int
    ) -> Int {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredSend(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeRawPointer?,
        _: Int,
        _: Int32
    ) -> Int {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredSendTo(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeRawPointer?,
        _: Int,
        _: Int32,
        _: UnsafeRawPointer?,
        _: UInt32
    ) -> Int {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredRecvFrom(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeMutableRawPointer?,
        _: Int,
        _: Int32,
        _: UnsafeMutableRawPointer?,
        _: UnsafeMutablePointer<UInt32>?
    ) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPRead(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeMutableRawPointer?,
        _: Int,
        _: Int64
    ) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPWrite(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeRawPointer?,
        _: Int,
        _: Int64
    ) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSeek(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: Int64,
        _: CInt
    ) -> Int64 {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSync(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPipe(
        _: UnsafeMutableRawPointer?,
        _: UnsafeMutablePointer<CInt>?,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredLock(_: UnsafeMutableRawPointer?, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredStat(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeMutablePointer<UInt64>?,
        _: UnsafeMutablePointer<UInt32>?,
        _: UnsafeMutablePointer<Int64>?,
        _: UnsafeMutablePointer<UInt64>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredTruncate(_: UnsafeMutableRawPointer?, _: CInt, _: Int64) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredDuplicate(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredIsNonBlocking(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSetNonBlocking(_: UnsafeMutableRawPointer?, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredWritev(_: UnsafeMutableRawPointer?, _: CInt, _: UnsafeRawPointer?, _: CInt) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReadv(_: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: CInt) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredGetErrno(_: UnsafeMutableRawPointer?) -> Int32 {
        0
    }
    @usableFromInline
    internal func unconfiguredSocket(_: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSocketPair(
        _: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: CInt, _: CInt, _: UnsafeMutablePointer<CInt>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredBind(_: UnsafeMutableRawPointer?, _: CInt, _: UnsafeRawPointer?, _: UInt32) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredListen(_: UnsafeMutableRawPointer?, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredAccept(
        _: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: UnsafeMutablePointer<UInt32>?, _: CInt,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredConnect(_: UnsafeMutableRawPointer?, _: CInt, _: UnsafeRawPointer?, _: UInt32) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredShutdown(_: UnsafeMutableRawPointer?, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredGetSockName(
        _: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredGetPeerName(
        _: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSetSockOpt(
        _: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: UnsafeRawPointer?, _: UInt32
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredGetSockOpt(
        _: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: UnsafeMutableRawPointer?,
        _: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReactorCreate(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReactorCtl(_: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: UInt32, _: UInt64)
        -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReactorPoll(
        _: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: CInt, _: Int64
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredProcessSpawn(
        _: UnsafeMutableRawPointer?,
        _: UnsafeMutablePointer<CInt>?,
        _: UnsafeMutablePointer<CInt>?,
        _: UnsafePointer<CChar>,
        _: UnsafePointer<UnsafePointer<CChar>?>,
        _: UnsafePointer<UnsafePointer<CChar>?>?,
        _: UnsafeRawPointer?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredProcessWaitPid(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: CInt,
        _: UnsafeMutablePointer<CInt>?,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredProcessKill(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: CInt,
        _: CInt,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredProcessPeekExited(
        _: UnsafeMutableRawPointer?,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredAccess(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredVolumeInfo(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafeMutablePointer<UInt64>?,
        _: UnsafeMutablePointer<UInt64>?,
        _: UnsafeMutablePointer<UInt64>?,
        _: UnsafeMutablePointer<UInt64>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPoll(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UInt32,
        _: CInt,
        _: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPreallocate(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UInt64
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredLstat(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafeMutablePointer<UInt64>?,
        _: UnsafeMutablePointer<UInt32>?,
        _: UnsafeMutablePointer<Int64>?,
        _: UnsafeMutablePointer<UInt64>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSymlink(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafePointer<CChar>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReadlink(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafeMutablePointer<CChar>?,
        _: Int
    ) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredCloneFile(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafePointer<CChar>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredChmod(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UInt32
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredFchmod(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UInt32
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredHardLink(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafePointer<CChar>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredUtimens(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: Int64
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredChdir(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
#endif
