import Foundation
import XCTest
@testable import TrailCore

final class NetworkTests: XCTestCase {
    private let id = String(repeating:"7",count:32)
    private func reply(_ request: NetworkPacket, _ payload: [UInt8]) -> NetworkPacket {
        NetworkPacket(sender:request.receiver,receiver:2,sequence:request.sequence,flags:0xc0,
                      group:request.group,command:request.command,payload:payload)
    }

    private func transport(_ flow: inout CameraNetwork, subscribe: Bool, at now: TimeInterval) {
        flow.releaseRemote(identifier:id,at:now-2)
        flow.released(at:now-1.8)
        XCTAssertNil(flow.tick(at:now-0.6))
        flow.connected(at:now-0.5)
        flow.primaryReady(subscribe:subscribe,at:now)
    }

    private func open(_ flow: inout CameraNetwork) -> NetworkPacket? {
        transport(&flow,subscribe:false,at:-0.3)
        flow.armed(at:-0.25)
        return flow.tick(at:0)
    }

    private func ready() throws -> CameraNetwork {
        var flow = CameraNetwork(seed:100)
        _ = open(&flow)
        let pair = try XCTUnwrap(flow.tick(at:0.2))
        XCTAssertNil(flow.receive(reply(pair,[0,1]),at:0.3))
        XCTAssertEqual(flow.phase,.confirmIdle)
        flow.confirmIdle(at:0.35)
        let change = try XCTUnwrap(flow.tick(at:0.6))
        XCTAssertEqual(change.receiver,8)
        XCTAssertEqual(change.command,0xe1)
        XCTAssertEqual(change.payload,[0x1a])
        XCTAssertNil(flow.receive(reply(change,[0]),at:1))
        XCTAssertEqual(flow.phase,.credentials)
        return flow
    }

    func testInteroperabilityAndFragmentedNotifications() throws {
        var flow = CameraNetwork(seed:0xcb1a)
        let packet = try XCTUnwrap(open(&flow))
        let bytes = Data([0x55,0x0f,0x04,0xa2,0x02,0xf0,0x1b,0xcb,0x40,0,0x2b,4,0,0x9a,0xb9])
        XCTAssertEqual(packet.encode(),bytes)
        var decoder = NetworkPacket.Decoder()
        var broken = bytes
        broken[12] ^= 1
        let status = OsmoFrame(group:29,command:2,type:0,sequence:4,body:[1,1,0,0,0,0,0]).encode()
        XCTAssertTrue(decoder.feed(status + broken + bytes.prefix(7)).isEmpty)
        XCTAssertEqual(decoder.feed(bytes.dropFirst(7) + bytes),[packet,packet])
        let long = reply(packet,[UInt8](repeating:1,count:330))
        XCTAssertEqual(decoder.feed(long.encode()),[long])
    }

    func testPhysicalApprovalBeforeSwitchingMode() throws {
        var flow = CameraNetwork()
        _ = open(&flow)
        let request = try XCTUnwrap(flow.tick(at:0.2))
        XCTAssertEqual(request.payload,[32] + Array(id.utf8) + [4] + Array("osmo".utf8))
        _ = flow.receive(reply(request,[0,2]),at:0.4)
        XCTAssertEqual(flow.phase,.approval)
        XCTAssertNil(flow.join(name:"Demo",password:"test-only",at:1))
        XCTAssertEqual(flow.tick(at:3)?.command,0x2b)
        let consent = NetworkPacket(sender:7,receiver:2,sequence:0x1234,flags:0x40,group:7,command:0x46,payload:[1])
        let ack = try XCTUnwrap(flow.receive(consent,at:4))
        XCTAssertEqual(ack.encode(),Data([0x55,0x0e,4,0x66,2,7,0x34,0x12,0xc0,7,0x46,1,0xa4,0x5c]))
        XCTAssertEqual(flow.phase,.confirmIdle)
        flow.confirmIdle(at:4)
        XCTAssertNil(flow.tick(at:4.1))
        XCTAssertEqual(flow.tick(at:4.3)?.payload,[0x1a])
        XCTAssertNil(flow.join(name:"Demo",password:"test-only",at:5))
    }

    func testJoinRequiresExactResponseAndDoesNotStartStream() throws {
        var flow = try ready()
        let join = try XCTUnwrap(flow.join(name:"家 5G",password:"test-only",at:2))
        XCTAssertEqual(join.group,7)
        XCTAssertEqual(join.command,0x47)
        XCTAssertEqual(join.payload,[6] + Array("家 5G".utf8) + [9] + Array("test-only".utf8))
        XCTAssertNil(flow.join(name:"Demo",password:"test-only",at:2.1))
        let stale = NetworkPacket(sender:7,receiver:2,sequence:join.sequence &- 1,flags:0xc0,group:7,command:0x47,payload:[0,0])
        _ = flow.receive(stale,at:3)
        XCTAssertEqual(flow.phase,.joining)
        let pulse = try XCTUnwrap(flow.tick(at:5))
        XCTAssertEqual(pulse.command,0x2b)
        _ = flow.receive(reply(pulse,[0,0]),at:6)
        XCTAssertEqual(flow.phase,.joining)
        XCTAssertNil(flow.receive(reply(join,[0,0]),at:12))
        XCTAssertEqual(flow.phase,.accepted)
        XCTAssertEqual(flow.tick(at:12.5)?.command,0x0c)
        XCTAssertEqual(flow.tick(at:13)?.command,0x2b)
        let restore = try XCTUnwrap(flow.leave("结束",at:24))
        XCTAssertEqual(restore.payload,[1])
        _ = flow.receive(reply(restore,[0]),at:25)
        XCTAssertFalse(flow.phase.active)
        XCTAssertNil(flow.tick(at:50))
    }

    func testFailureReturnsToVideoAndIgnoresLateJoin() throws {
        for reason in ["failure","timeout","cancel"] {
            var flow = try ready()
            let join = try XCTUnwrap(flow.join(name:"Demo",password:"test-only",at:2))
            let restore: NetworkPacket?
            switch reason {
            case "failure": restore = flow.receive(reply(join,[1,255]),at:5)
            case "timeout": restore = flow.tick(at:43)
            default: restore = flow.leave("取消",at:5)
            }
            XCTAssertEqual(restore?.command,0xe1)
            XCTAssertEqual(restore?.payload,[1])
            XCTAssertEqual(flow.phase,.leaving)
            _ = flow.receive(reply(join,[0,0]),at:44)
            XCTAssertEqual(flow.phase,.leaving)
            XCTAssertNil(flow.tick(at:51))
            XCTAssertFalse(flow.phase.active)
        }
    }

    func testInterruptedJoinNeverResendsCredentials() throws {
        var flow = try ready()
        let packet = try XCTUnwrap(flow.join(name:"Demo",password:"test-only",at:2))
        flow.interrupted("lost")
        XCTAssertNil(flow.tick(at:20))
        XCTAssertNil(flow.receive(reply(packet,[0,0]),at:21))
        XCTAssertEqual(flow.phase,.finished("lost"))
        transport(&flow,subscribe:false,at:22)
        flow.armed(at:22)
        XCTAssertEqual(flow.tick(at:22.3)?.command,0x2b)
        XCTAssertNil(flow.join(name:"Demo",password:"test-only",at:23))
    }

    func testRejectedOrExpiredPairingDoesNotChangeMode() throws {
        for answer: [UInt8] in [[0,2],[1,0],[]] {
            var flow = CameraNetwork()
            _ = open(&flow)
            let req = try XCTUnwrap(flow.tick(at:0.3))
            XCTAssertNil(flow.receive(reply(req,answer),at:1))
            XCTAssertNil(flow.tick(at:38))
            XCTAssertFalse(flow.phase.active)
        }
    }

    func testSetupWaitsForCallbacksAndCancellationStopsWrites() {
        var flow = CameraNetwork()
        transport(&flow,subscribe:true,at:0)
        flow.armed(at:0.1)
        XCTAssertEqual(flow.phase,.subscribing)
        XCTAssertNil(flow.tick(at:1))
        flow.subscribed(at:1)
        XCTAssertEqual(flow.phase,.arming)
        XCTAssertNil(flow.tick(at:2))
        flow.armed(at:2)
        XCTAssertNil(flow.tick(at:2.1))
        XCTAssertEqual(flow.tick(at:2.3)?.command,0x2b)
        XCTAssertNil(flow.leave("cancel",at:2.4))
        flow.subscribed(at:3)
        flow.armed(at:3)
        XCTAssertNil(flow.tick(at:4))
        XCTAssertEqual(flow.phase,.finished("cancel"))
        for subscribe in [false,true] {
            transport(&flow,subscribe:subscribe,at:5)
            XCTAssertNil(flow.tick(at:11))
            XCTAssertFalse(flow.phase.active)
            XCTAssertEqual(flow.attempts,0)
        }
    }

    func testOnlyPairIsRetriedThreeTimesAndFailureIsSpecific() throws {
        var flow = CameraNetwork()
        _ = open(&flow)
        let first = try XCTUnwrap(flow.tick(at:0.2))
        XCTAssertEqual(first.sequence,0x8092)
        XCTAssertNil(flow.tick(at:2.6))
        XCTAssertEqual(flow.tick(at:2.8),first)
        XCTAssertEqual(flow.tick(at:5.4),first)
        XCTAssertNil(flow.tick(at:8))
        XCTAssertEqual(flow.attempts,3)
        guard case .finished(let reason) = flow.phase else { return XCTFail() }
        XCTAssertTrue(reason.contains("没有收到蓝牙通知"))
        XCTAssertNil(flow.receive(reply(first,[0,1]),at:9))
        XCTAssertNil(flow.tick(at:10))
    }

    func testPairingRequiresMatchingResponseEvenAfterRetry() throws {
        var flow = CameraNetwork()
        _ = open(&flow)
        let request = try XCTUnwrap(flow.tick(at:0.2))
        func response(_ seq: UInt16, _ flags: UInt8) -> NetworkPacket {
            NetworkPacket(sender:7,receiver:2,sequence:seq,flags:flags,group:7,command:0x45,payload:[0,2])
        }
        _ = flow.receive(response(8,0x80),at:1)
        _ = flow.receive(response(request.sequence,0x40),at:2)
        XCTAssertEqual(flow.tick(at:2.9),request)
        _ = flow.receive(response(request.sequence,0x80),at:3)
        XCTAssertEqual(flow.phase,.approval)
        XCTAssertEqual(flow.tick(at:6)?.command,0x2b)
        XCTAssertEqual(flow.attempts,2)
        XCTAssertNil(flow.join(name:"Demo",password:"test-only",at:7))
    }

    func testFreshConnectionMustReleaseAndWaitBeforeOpening() {
        var flow = CameraNetwork()
        flow.releaseRemote(identifier:id,at:0)
        flow.connected(at:0.1)
        flow.primaryReady(subscribe:false,at:0.2)
        XCTAssertEqual(flow.phase,.releasing)
        flow.released(at:1)
        XCTAssertNil(flow.tick(at:1.9))
        XCTAssertEqual(flow.phase,.settlingRadio)
        XCTAssertNil(flow.tick(at:2))
        XCTAssertEqual(flow.phase,.reconnecting)
        flow.connected(at:2.5)
        XCTAssertEqual(flow.phase,.discovering)
        XCTAssertNil(flow.leave("cancel",at:3))
        flow.primaryReady(subscribe:true,at:4)
        flow.subscribed(at:5)
        XCTAssertNil(flow.tick(at:6))
        XCTAssertEqual(flow.phase,.finished("cancel"))
    }

    func testConfirmationIsRequiredAfterCameraAccepts() throws {
        var flow = CameraNetwork()
        _ = open(&flow)
        let request = try XCTUnwrap(flow.tick(at:0.2))
        _ = flow.receive(reply(request,[0,1]),at:0.4)
        XCTAssertEqual(flow.tick(at:3)?.command,0x2b)
        XCTAssertNil(flow.join(name:"Demo",password:"test-only",at:4))
        flow.confirmIdle(at:47)
        XCTAssertNil(flow.tick(at:48))
        XCTAssertFalse(flow.phase.active)
    }

    func testNotificationCountersDoNotCountRemoteAsPairing() throws {
        var flow = CameraNetwork()
        _ = open(&flow)
        _ = flow.tick(at:0.2)
        flow.noteNotification(first:0xaa,frames:0)
        flow.noteNotification(first:0x55,frames:1)
        XCTAssertEqual(flow.notifications,2)
        XCTAssertEqual(flow.remoteNotifications,1)
        XCTAssertEqual(flow.decoded,1)
        XCTAssertEqual(flow.replies,0)
        XCTAssertNil(flow.tick(at:10))
        _ = open(&flow)
        XCTAssertEqual(flow.notifications,0)
        XCTAssertEqual(flow.decoded,0)
    }

    func testBackgroundOnlyRetainsConfirmedJoin() throws {
        var flow = try ready()
        XCTAssertTrue(flow.phase.requiresForeground)
        let join = try XCTUnwrap(flow.join(name:"Demo",password:"test-only",at:2))
        XCTAssertTrue(flow.phase.requiresForeground)
        _ = flow.receive(reply(join,[0,0]),at:3)
        XCTAssertFalse(flow.phase.requiresForeground)
        let read = try XCTUnwrap(flow.tick(at:3.5))
        _ = flow.receive(reply(read,[0,2,1,2,3,4,5]),at:3.6)

        // Multiple wake sources after suspension must not burst writes or resend credentials.
        XCTAssertEqual(flow.tick(at:90)?.command,0x2b)
        XCTAssertNil(flow.tick(at:90.01))
        XCTAssertNil(flow.tick(at:92))
        XCTAssertEqual(flow.tick(at:93)?.command,0x2b)
        XCTAssertEqual(flow.phase,.accepted)
        XCTAssertEqual(flow.stationMAC,[2,1,2,3,4,5])
        let leave = try XCTUnwrap(flow.leave("退出",at:94))
        XCTAssertEqual(leave.command,0xe1)
        XCTAssertEqual(leave.payload,[1])
        XCTAssertFalse(flow.phase.requiresForeground)
        XCTAssertNil(flow.stationMAC)
        _ = flow.receive(reply(leave,[0]),at:95)
        XCTAssertFalse(flow.phase.active)
        XCTAssertNil(flow.tick(at:150))
    }

    func testInterruptedJoinCannotResumeFromLateReply() throws {
        var flow = try ready()
        let join = try XCTUnwrap(flow.join(name:"Demo",password:"test-only",at:2))
        if flow.phase.requiresForeground { _ = flow.leave("后台",at:3) }
        _ = flow.receive(reply(join,[0,0]),at:4)
        XCTAssertEqual(flow.phase,.leaving)
        XCTAssertNil(flow.tick(at:5))
        XCTAssertNil(flow.stationMAC)
    }

    func testNetworkInputUsesUTF8ByteLengths() {
        XCTAssertNil(CameraNetwork.validation(String(repeating:"a",count:32),String(repeating:"b",count:63)))
        XCTAssertNotNil(CameraNetwork.validation(String(repeating:"家",count:11),"test-only"))
        XCTAssertNotNil(CameraNetwork.validation("Demo","short"))
        XCTAssertNotNil(CameraNetwork.validation("Demo",String(repeating:"a",count:64)))
        XCTAssertNotNil(CameraNetwork.validation("Demo\n","test-only"))
        XCTAssertNotNil(CameraNetwork.validation(" ","test-only"))
    }

    func testStationReadIsScopedAndNeverConfusesBluetoothOrJoinWithLAN() throws {
        var flow = try ready()
        let join = try XCTUnwrap(flow.join(name:"Demo",password:"test-only",at:2))
        _ = flow.receive(reply(join,[0,0]),at:3)
        XCTAssertNil(flow.stationMAC)
        let read = try XCTUnwrap(flow.tick(at:3.4))
        XCTAssertEqual(read.command,0x0c)
        XCTAssertEqual(read.group,7)
        XCTAssertTrue(read.payload.isEmpty)
        for body: [UInt8] in [[],[0,0,0,0,0,0,0],[0,1,2,3,4,5,6],[1,2,3,4,5,6,7]] {
            _ = flow.receive(reply(read,body),at:3.6)
            XCTAssertNil(flow.stationMAC)
        }
        let valid: [UInt8] = [0,2,1,2,3,4,5]
        let next = try XCTUnwrap(flow.tick(at:5.5))
        _ = flow.receive(reply(read,valid),at:5.6)
        XCTAssertNil(flow.stationMAC)
        _ = flow.receive(reply(next,valid),at:5.7)
        XCTAssertEqual(flow.stationMAC,Array(valid.dropFirst()))
        XCTAssertEqual(flow.tick(at:9)?.command,0x2b)
        _ = flow.leave("退出",at:10)
        XCTAssertNil(flow.stationMAC)
        _ = flow.receive(reply(next,valid),at:10.1)
        XCTAssertNil(flow.stationMAC)
    }

    func testStationReadTimeoutPreservesWiFiAndAllowsRetry() throws {
        var flow = try ready()
        let join = try XCTUnwrap(flow.join(name:"Demo",password:"test-only",at:2))
        _ = flow.receive(reply(join,[0,0]),at:3)
        for t in [3.5,5.6,7.7] { XCTAssertEqual(flow.tick(at:t)?.command,0x0c) }
        _ = flow.tick(at:10)
        XCTAssertTrue(flow.identityUnavailable)
        XCTAssertEqual(flow.phase,.accepted)
        flow.refreshIdentity(at:11)
        XCTAssertFalse(flow.identityUnavailable)
        XCTAssertEqual(flow.tick(at:12)?.command,0x0c)
    }

    func testTemporaryServerIsRestrictedAndUsesTuyingPort() {
        XCTAssertEqual(CameraReachability.temporaryServer(" 192.168.1.20 "), "http://192.168.1.20:8787")
        XCTAssertEqual(CameraReachability.temporaryServer("10.1.2.3:8090"), "http://10.1.2.3:8090")
        XCTAssertEqual(CameraReachability.temporaryServer("https://172.17.0.2/"), "https://172.17.0.2")
        for input in ["", "127.0.0.1", "203.0.113.5", "http://user@10.1.1.2", "10.1.1.2:65536",
                      "https://example.com", "10.1.1.2:88/path", "http://10.1.1.2?x=1"] {
            XCTAssertNil(CameraReachability.temporaryServer(input))
        }
    }

    func testNetworkErrorsAreDistinctFromCameraReachability() {
        XCTAssertTrue(CameraReachability.offline(-1001).networkAdvice?.contains("超时") == true)
        XCTAssertTrue(CameraReachability.offline(-1009).networkAdvice?.contains("本地网络") == true)
        XCTAssertTrue(CameraReachability.offline(-1022).networkAdvice?.contains("-1022") == true)
        XCTAssertNil(CameraReachability.waiting.networkAdvice)
    }

    func testOnlyCorrelatedReachablePrivateAddressMayDisplay() {
        func result(_ ip: String, nonce: String = "test", state: String = "reachable") -> CameraReachability {
            let body = Data("{\"nonce\":\"\(nonce)\",\"state\":\"\(state)\",\"ip\":\"\(ip)\"}".utf8)
            return .decode(body,status:200,nonce:"test")
        }
        XCTAssertEqual(result("192.168.0.9"),.reachable("192.168.0.9"))
        XCTAssertEqual(result("10.0.1.2",nonce:"stale"),.unavailable)
        for ip in ["1.2.3.4","192.168.0.256","127.0.0.1","192.168.1.01","172.32.0.1"] {
            XCTAssertEqual(result(ip),.unavailable)
        }
        XCTAssertEqual(result("192.168.0.9",state:"waiting"),.waiting)
        XCTAssertEqual(result("192.168.0.9",state:"unconfirmed"),.unconfirmed)
        XCTAssertEqual(CameraReachability.decode(Data(),status:404,nonce:"test"),.unsupported)
        XCTAssertEqual(CameraReachability.decode(Data(),status:200,nonce:"test"),.unavailable)
    }
}

extension NetworkTests {
    func testRememberOnlyAfterPositiveJoinReply() throws {
        var flow = try ready()
        var form = HomeNetworkForm()
        form.name = "测试 5G"
        form.password = " test-only "
        form.remember = true
        let login = try XCTUnwrap(form.submit())
        XCTAssertTrue(form.password.isEmpty)
        let request = try XCTUnwrap(flow.join(name:login.name,password:login.password,at:2))
        XCTAssertNil(form.transition(to:flow.phase))
        _ = flow.receive(reply(request,[0,0]),at:3)
        XCTAssertEqual(form.transition(to:flow.phase),login)
        XCTAssertNil(form.transition(to:.accepted))
        let data = try JSONEncoder().encode(login)
        form.open(try JSONDecoder().decode(HomeNetworkLogin.self,from:data))
        XCTAssertEqual(form.saved,login)
        XCTAssertEqual(form.submit(),login)
        XCTAssertNil(form.transition(to:.accepted))
    }

    func testForgetSwitchAndTemporaryNetwork() throws {
        var form = HomeNetworkForm()
        let old = HomeNetworkLogin(name:"Demo",password:"test-only")
        form.open(old)
        form.edit()
        XCTAssertNil(form.saved)
        XCTAssertEqual(form.name,old.name)
        XCTAssertTrue(form.password.isEmpty)
        form.password = "test-only"
        form.name = "Guest"
        XCTAssertTrue(form.password.isEmpty)
        XCTAssertNil(form.submit())
        form.password = "guest-only"
        XCTAssertFalse(form.remember)
        XCTAssertEqual(form.submit()?.name,"Guest")
        XCTAssertNil(form.transition(to:.accepted))
        form.open(old)
        form.open(nil)
        XCTAssertNil(form.submit())
        form.open(HomeNetworkLogin(name:"Demo",password:"short"))
        XCTAssertNil(form.saved)
    }

    func testFailedOrCancelledJoinNeverSaves() throws {
        for phase in [CameraNetwork.Phase.leaving,.finished("timeout"),.idle,.credentials] {
            var form = HomeNetworkForm()
            form.name = "Demo"
            form.password = "test-only"
            form.remember = true
            XCTAssertNotNil(form.submit())
            XCTAssertNil(form.transition(to:.joining))
            XCTAssertNil(form.transition(to:phase))
            XCTAssertNil(form.transition(to:.accepted))
            XCTAssertTrue(form.password.isEmpty)
        }
    }
}
