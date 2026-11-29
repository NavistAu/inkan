import CryptoKit
import Foundation

// The agent's parts that decide: who the peer is, its session, the queue, the key exchange, and which way
// `inkan open` goes. The agent end to end is in e2e.sh.

func registerAgentTests() {
    test("peer: this build over a real socket is admitted; a token that names no process, or a stale one, is not") {
        var fds: [Int32] = [0, 0]
        check(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0, "socketpair")
        defer { close(fds[0]); close(fds[1]) }
        guard let peer = peerToken(fds[0]), let me = selfToken() else { return check(false, "tokens") }
        check(peer.data == me.data && peer.pid == getpid(), "LOCAL_PEERTOKEN is the peer's audit token")
        check(pidVersion(getpid()) == me.pidVersion, "the kernel's pid version is the token's")
        check(sameBuild(peer), "this build is its own peer")
        var stale = me
        stale.val.7 &+= 1   // the pid's earlier or later process
        check(!sameBuild(stale), "a token with another pid version")
        var nobody = me
        nobody.val.5 = 999_999
        check(!sameBuild(nobody), "a token whose pid is not there")
        check(!injectable(pid: getpid(), token: me), "the test build is hardened, read by token")
        check(injectable(pid: 999_999, token: nobody), "unreadable by token counts as injectable")
    }
    test("peer: another session, a remote one or one without the console gets no window") {
        let console: UInt64 = 0x10 | 0x20 | sessionConsole | 0x4000   // graphic-access, tty, console-access, authenticated: measured
        check(sessionRefusal(peer: 100018, own: (100018, console)) == nil, "the same console session")
        check(sessionRefusal(peer: 113834, own: (100018, console))?.contains("another login session") == true, "an SSH login's own session")
        check(sessionRefusal(peer: 7, own: (7, 0x20 | sessionRemote | 0x4000)) != nil, "remote")
        check(sessionRefusal(peer: 7, own: (7, 0x20 | 0x4000)) != nil, "no console access")
        check(sessionRefusal(peer: 7, own: nil) != nil, "unreadable")
        check(ownSession() != nil, "this process's session reads")
    }
    test("caller: resolved for a child, as the child resolves it for itself") {
        check(resolveCaller(child: getpid()) == resolveCaller(), "the same caller")
        check(parent(of: getpid()) == getppid() && !swapped(parent: getppid(), child: getpid()), "this process and its parent")
        check(resolveCaller(child: 999_999).pid == 0 && !resolveCaller(child: 999_999).verified, "a child that is not there has no caller")
    }
    test("queue: oldest first, the dead removed, nothing shown until asked, then one after another") {
        var q = Waitlist<Int>()
        for i in 1...3 { check(q.add(i), "add \(i)") }
        check(!q.due(queueFirst: true) && q.due(queueFirst: false), "the queue first waits; at once does not")
        check(q.prune { $0 != 2 } == [2] && q.items == [1, 3], "a dead client leaves at once")
        check(!q.ask() && q.asked, "asked")
        check(q.due(queueFirst: true) && q.take() == 1, "asking shows the oldest")
        check(!q.due(queueFirst: true), "one window at a time")
        check(q.ask(), "asked again while it is up: brought forward")
        q.done()
        check(q.due(queueFirst: true) && q.take() == 3, "the next follows once it ends")
        q.done()
        check(!q.asked && !q.due(queueFirst: true), "empty: the ask is spent")
        check(q.add(4) && !q.due(queueFirst: true), "a later request waits for the next ask")
        check(q.prune { _ in false } == [4] && !q.asked, "all gone")
        var e = Waitlist<Int>()
        check(!e.ask() && !e.asked, "an ask with nothing waiting is not kept for the next request")
        for i in 0..<Waitlist<Int>.cap { _ = e.add(i) }
        check(!e.add(99) && e.items.count == 64, "64 wait; more are refused")
    }
    test("key exchange: the head alone makes the key; it opens its blob and no other") {
        let key = SoftKey(key: P256.KeyAgreement.PrivateKey())
        let a = try parseBlob(try sealed(plain: "first", key: key)), b = try parseBlob(try sealed(plain: "second", key: key))
        let head = try parseBlob(a.head, head: true)
        check(head.box.isEmpty && head.header == a.header && head.aad == a.aad, "a head parses, and has no box")
        let k = try blobKey(head, with: key)
        let opened = try openBox(a, with: k), whole = try openBlob(a, with: key)
        check(String(decoding: opened, as: UTF8.self) == "first", "the key opens the box")
        check(opened == whole, "the same as opening the whole blob")
        check(fails("bad_blob") { try openBox(b, with: k) }, "the key of one blob does not open another")
        check(k.withUnsafeBytes { $0.count } == 32, "32 bytes")
        check(fails("bad_blob") { try parseBlob(a.head.dropLast(), head: true) }, "a truncated head")
        check(fails("bad_blob") { try parseBlob(a.head + Data([0]), head: true) }, "a head with more after it")
        check(fails("bad_blob") { try parseBlob(a.head) }, "a head is not a blob")
        check(fails("bad_blob") { try blobKey(head, with: SoftKey(key: P256.KeyAgreement.PrivateKey())) }, "another key")
    }
    test("fallback: the agent when it answers, the one-shot when there is none, fail closed in a sandbox") {
        check(route(connectError: 0) == .agent, "connected")
        for e in [ENOENT, ECONNREFUSED, ENAMETOOLONG, ENOTSOCK] { check(route(connectError: e) == .oneShot, "errno \(e)") }
        check(route(connectError: EPERM) == .sandboxed, "EPERM: the sandbox does not list the socket")
        check(sandboxRefusal("/x/agent.sock").code == 3 && sandboxRefusal("/x/agent.sock").detail.contains("/x/agent.sock"), "exit 3, naming the path")
        let d = freshDir()
        check(agentSocketPath() == d.appendingPathComponent("agent.sock").path, "in the data folder")
        check(route(connectError: connectUnix(agentSocketPath()).err) == .oneShot, "no agent here: the one-shot")
        check(connectUnix("/" + String(repeating: "x", count: 120)).err == ENAMETOOLONG, "too long for a socket")
    }
    test("the agent's errors pass through with their exit codes") {
        for (n, c) in Fail.codes { check(Fail.relayed(n, "d").code == c && Fail.relayed(n, "d").name == n, n) }
        check(Fail.relayed("nonsense", "d").code == 1 && Fail.relayed("nonsense", "d").name == "internal", "an unknown name is internal")
    }
    test("a line: one JSON object; more after it, or none, is nothing") {
        var fds: [Int32] = [0, 0]
        _ = socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        defer { close(fds[0]); close(fds[1]) }
        check(connected(fds[0]), "silent and there")
        check(sendLine(fds[1], ["a": 1]) && readLine(fds[0], max: 100)?["a"] as? Int == 1, "round trip")
        _ = "{\"a\":1}\n{\"b\":2}\n".withCString { write(fds[1], $0, strlen($0)) }
        check(!connected(fds[0]), "a peer that says more is not silent")
        check(readLine(fds[0], max: 100) == nil, "two lines at once")
        _ = "[1]\n".withCString { write(fds[1], $0, strlen($0)) }
        check(readLine(fds[0], max: 100) == nil, "not an object")
        _ = String(repeating: "x", count: 300).withCString { write(fds[1], $0, strlen($0)) }
        check(readLine(fds[0], max: 100) == nil, "past the limit")
    }
}
