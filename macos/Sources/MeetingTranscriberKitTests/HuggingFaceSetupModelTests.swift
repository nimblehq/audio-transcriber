import Foundation
import MeetingTranscriberKit

private func runBlockingHF(_ operation: @escaping () async -> Void) {
    let semaphore = DispatchSemaphore(value: 0)
    Task { await operation(); semaphore.signal() }
    semaphore.wait()
}

private func makeClient() -> APIClient {
    APIClient(baseURL: URL(string: "http://127.0.0.1:9999")!, session: MockURLProtocol.makeSession())
}

private func makeModel(_ status: String = AccessFixtures.status()) -> HuggingFaceSetupModel {
    HuggingFaceSetupModel(client: makeClient(), initial: AccessFixtures.decodeStatus(status),
                          pollInterval: 1_000_000, maxPolls: 50)
}

/// Thread-safe request log: the mock handler runs on URL-loading queues.
private final class RequestLog {
    private let lock = NSLock()
    private var entries: [(path: String, body: String)] = []

    func add(_ request: URLRequest, _ body: Data) {
        lock.lock(); defer { lock.unlock() }
        entries.append((request.url!.path, String(data: body, encoding: .utf8) ?? ""))
    }

    var paths: [String] { lock.lock(); defer { lock.unlock() }; return entries.map(\.path) }
    var bodies: [String] { lock.lock(); defer { lock.unlock() }; return entries.map(\.body) }

    func count(_ suffix: String) -> Int { paths.filter { $0.hasSuffix(suffix) }.count }
}

private func ok(_ json: String) -> MockURLProtocol.Stub { .init(status: 200, body: Data(json.utf8)) }

func runHuggingFaceSetupModelTests() {
    suite("Setup phase from status") {
        expectEqual(HuggingFaceSetupPhase.from(AccessFixtures.decodeStatus(AccessFixtures.status())),
                    .step(.intro), "idle → intro (#159 AC-1)")
        let accessFailed = AccessFixtures.status(state: "failed", error: "HuggingFace access is incomplete",
                                                 failure: "access", accessCheck: AccessFixtures.twoOfThree)
        expectEqual(HuggingFaceSetupPhase.from(AccessFixtures.decodeStatus(accessFailed)),
                    .checklist(AccessFixtures.decodeCheck(AccessFixtures.twoOfThree)),
                    "access failure → checklist, not raw error (BR-19)")
        let otherFailed = AccessFixtures.status(state: "failed", error: "disk full", failure: "other")
        expectEqual(HuggingFaceSetupPhase.from(AccessFixtures.decodeStatus(otherFailed)),
                    .failed(message: "disk full"), "other failure → failed")
    }

    suite("Next and Back walk the guided steps in order and stop at both ends (BR-1)") {
        let model = makeModel()
        expectEqual(model.phase, .step(.intro), "opens on the intro")
        expectEqual(model.back(), .step(.intro), "back on the intro stays")
        expectEqual(model.next(), .step(.account), "1. account")
        expectEqual(model.next(), .step(.conditions), "2. conditions")
        expectEqual(model.next(), .step(.createToken), "3. create token")
        expectEqual(model.next(), .step(.pasteToken), "4. paste token")
        expectEqual(model.next(), .step(.pasteToken), "next on the last step stays")
        expectEqual(model.back(), .step(.createToken), "back one step")
    }

    suite("Next and Back do nothing outside the guided steps") {
        let failed = AccessFixtures.status(state: "failed", error: "disk full", failure: "other")
        let model = makeModel(failed)
        expectEqual(model.next(), .failed(message: "disk full"), "next ignored")
        expectEqual(model.back(), .failed(message: "disk full"), "back ignored")
    }

    suite("The model keeps the guide data from provisioning (BR-3)") {
        let model = makeModel()
        expectEqual(model.guide?.gatedModels.map(\.repoId), AccessFixtures.models.map(\.repo), "gated models")
    }

    suite("Submit trims the token, then checks; all granted starts the download (EC-1, BR-13)") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            let path = request.url!.path
            if path.hasSuffix("/provisioning/token") { return ok(AccessFixtures.status()) }
            if path.hasSuffix("/access-check") { return ok(AccessFixtures.allGranted) }
            return ok(AccessFixtures.status(state: "downloading", progress: 3))
        }
        runBlockingHF {
            let model = makeModel()
            let phase = await model.submit(token: "  hf_abc \n")
            expectEqual(phase, .downloading(progress: 3), "all granted → downloading")
        }
        expectEqual(log.paths.map { String($0.split(separator: "/").last!) },
                    ["token", "access-check", "models"], "token, check, then download")
        expect(log.bodies[0].contains("\"hf_token\":\"hf_abc\""), "token sent trimmed")
    }

    suite("A missing model shows the checklist and never starts the download (BR-13)") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            if request.url!.path.hasSuffix("/access-check") { return ok(AccessFixtures.twoOfThree) }
            return ok(AccessFixtures.status())
        }
        runBlockingHF {
            let phase = await makeModel().submit(token: "hf_abc")
            expectEqual(phase, .checklist(AccessFixtures.decodeCheck(AccessFixtures.twoOfThree)), "checklist")
        }
        expectEqual(log.count("/provisioning/models"), 0, "no download request")
    }

    suite("Check again re-runs with the stored token (BR-12)") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            if request.url!.path.hasSuffix("/access-check") {
                return ok(log.count("/access-check") == 1 ? AccessFixtures.twoOfThree : AccessFixtures.allGranted)
            }
            return ok(AccessFixtures.status(state: "downloading"))
        }
        runBlockingHF {
            let model = makeModel()
            _ = await model.submit(token: "hf_abc")
            let phase = await model.checkAgain()
            expectEqual(phase, .downloading(progress: 0), "fixed → download starts")
        }
        expectEqual(log.count("/provisioning/token"), 1, "token sent once, not re-entered")
        expectEqual(log.count("/access-check"), 2, "checked twice")
    }

    suite("A second Check again while one runs is ignored (EC-11)") {
        let log = RequestLog()
        let gate = DispatchSemaphore(value: 0)
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            if request.url!.path.hasSuffix("/access-check") {
                gate.wait()
                return ok(AccessFixtures.twoOfThree)
            }
            return ok(AccessFixtures.status())
        }
        let model = makeModel()
        let done = DispatchSemaphore(value: 0)
        Task { _ = await model.checkAgain(); done.signal() }
        for _ in 0..<500 where log.count("/access-check") == 0 { usleep(2_000) }
        expect(model.isChecking, "first check in flight")
        runBlockingHF {
            let phase = await model.checkAgain()
            expectEqual(phase, .checking, "second call returns at once")
        }
        gate.signal()
        done.wait()
        expectEqual(log.count("/access-check"), 1, "only one check request")
        expect(!model.isChecking, "check finished")
    }

    suite("409 from the service: wait for the running check and use its result") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            let path = request.url!.path
            if path.hasSuffix("/access-check") {
                return .init(status: 409, body: Data(#"{"detail":"check_in_progress"}"#.utf8))
            }
            let running = log.count("/api/provisioning") < 2
            return ok(AccessFixtures.status(accessCheck: running ? nil : AccessFixtures.twoOfThree, running: running))
        }
        runBlockingHF {
            let phase = await makeModel().checkAgain()
            expectEqual(phase, .checklist(AccessFixtures.decodeCheck(AccessFixtures.twoOfThree)),
                        "uses the other caller's result")
        }
        expectEqual(log.count("/access-check"), 1, "no second check request")
    }

    suite("Download stopped for access returns to the checklist (TD-4)") {
        MockURLProtocol.handler = { _, _ in
            ok(AccessFixtures.status(state: "failed", error: "HuggingFace access is incomplete", failure: "access",
                                     accessCheck: AccessFixtures.invalidToken))
        }
        runBlockingHF {
            let model = makeModel(AccessFixtures.status(state: "downloading"))
            let phase = await model.refresh()
            expectEqual(phase, .checklist(AccessFixtures.decodeCheck(AccessFixtures.invalidToken)), "checklist")
        }
    }

    suite("Skip clears the token and provisions Whisper only") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            if request.url!.path.hasSuffix("/models") {
                return ok(AccessFixtures.status(state: "downloading", progress: 1))
            }
            return ok(AccessFixtures.status())
        }
        runBlockingHF {
            let phase = await makeModel().skip()
            expectEqual(phase, .downloading(progress: 1), "downloads Whisper")
        }
        expect(log.bodies[0].contains("\"hf_token\":\"\""), "posts an empty token")
        expectEqual(log.count("/access-check"), 0, "no access check when skipping")
    }

    suite("Skip from any step finishes setup with transcription only (BR-17)") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            let path = request.url!.path
            if path.hasSuffix("/models") { return ok(AccessFixtures.status(state: "downloading", progress: 50)) }
            if path.hasSuffix("/provisioning/token") { return ok(AccessFixtures.status()) }
            return ok(#"{"provisioning_completed":true,"models_present":true,"whisper_model":"large-v3","diarization_available":false,"download_state":"completed","download_progress":100}"#)
        }
        runBlockingHF {
            let model = makeModel()
            _ = model.next()
            _ = model.next()
            expectEqual(model.phase, .step(.conditions), "on a middle step")
            expectEqual(await model.skip(), .downloading(progress: 50), "Whisper download starts")
            expectEqual(await model.refresh(), .completed(diarizationAvailable: false), "setup finishes")
        }
        expectEqual(log.count("/access-check"), 0, "no access check when skipping")
    }

    suite("Offline check keeps the token; Check again does not re-send it (#160 AC-4, EC-5)") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            if request.url!.path.hasSuffix("/access-check") { return ok(AccessFixtures.unreachable) }
            return ok(AccessFixtures.status())
        }
        runBlockingHF {
            let model = makeModel()
            let offline = HuggingFaceSetupPhase.checklist(AccessFixtures.decodeCheck(AccessFixtures.unreachable))
            expectEqual(await model.submit(token: "hf_abc"), offline, "offline → checklist")
            expectEqual(await model.checkAgain(), offline, "still offline → checklist")
        }
        expectEqual(log.count("/provisioning/token"), 1, "token stored once and never cleared")
        expectEqual(log.count("/access-check"), 2, "checked twice")
        expectEqual(log.count("/provisioning/models"), 0, "no download")
    }

    suite("A pending model does not block skipping (#160 AC-6, EC-8)") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            let path = request.url!.path
            if path.hasSuffix("/access-check") { return ok(AccessFixtures.onePending) }
            if path.hasSuffix("/models") { return ok(AccessFixtures.status(state: "downloading", progress: 1)) }
            return ok(AccessFixtures.status())
        }
        runBlockingHF {
            let model = makeModel()
            expectEqual(await model.submit(token: "hf_abc"),
                        .checklist(AccessFixtures.decodeCheck(AccessFixtures.onePending)), "pending → checklist")
            expectEqual(await model.skip(), .downloading(progress: 1), "skip starts the Whisper download")
        }
        expect(log.bodies.contains { $0.contains("\"hf_token\":\"\"") }, "skip clears the token")
    }
    suite("A download in Settings shows although provisioning is complete (#161 AC-2)") {
        let running = AccessFixtures.status(state: "downloading", progress: 40, completed: true, tokenStored: true)
        expectEqual(HuggingFaceSetupPhase.from(AccessFixtures.decodeStatus(running)), .downloading(progress: 40),
                    "running → progress")
        let access = AccessFixtures.status(state: "failed", error: "raw", failure: "access",
                                           accessCheck: AccessFixtures.twoOfThree, completed: true, tokenStored: true)
        expectEqual(HuggingFaceSetupPhase.from(AccessFixtures.decodeStatus(access)),
                    .checklist(AccessFixtures.decodeCheck(AccessFixtures.twoOfThree)), "access failure → checklist")
        let done = AccessFixtures.status(state: "completed", progress: 100, completed: true, tokenStored: true)
        expectEqual(HuggingFaceSetupPhase.from(AccessFixtures.decodeStatus(done)),
                    .completed(diarizationAvailable: true), "finished → completed")
    }

    suite("An update adds a gated model: only that model is flagged (#161 AC-3, BR-19, EC-9)") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            return ok(AccessFixtures.onlyNewMissing)
        }
        runBlockingHF {
            let model = makeModel(AccessFixtures.status(tokenStored: true))
            expectEqual(model.phase, .checking, "no intro for a stored token")
            let phase = await model.open()
            guard case let .checklist(result) = phase else { return expect(false, "expected a checklist, got \(phase)") }
            let flagged = AccessChecklistPresentation(result: result, guide: model.guide).lines
                .filter { $0.status != .granted }
            expectEqual(flagged.map(\.title), ["Speaker diarization community-1"], "one line to fix")
            _ = await model.open()
        }
        expectEqual(log.paths.map { String($0.split(separator: "/").last!) }, ["access-check"],
                    "one check per entry, token not re-sent, no download")
    }

    suite("Every grant in place: no step, straight to the download (#161 AC-4, BR-20)") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            if request.url!.path.hasSuffix("/access-check") { return ok(AccessFixtures.allGranted) }
            return ok(AccessFixtures.status(state: "downloading", progress: 10, tokenStored: true))
        }
        runBlockingHF {
            let model = makeModel(AccessFixtures.status(tokenStored: true))
            expectEqual(await model.open(), .downloading(progress: 10), "download starts")
            expectEqual(model.lastCheck, AccessFixtures.decodeCheck(AccessFixtures.allGranted), "the check passed")
        }
        expectEqual(log.count("/provisioning/token"), 0, "token not asked again")
    }

    suite("A revoked token flags the token line, not the models (#161 AC-5, EC-10)") {
        MockURLProtocol.handler = { _, _ in ok(AccessFixtures.invalidToken) }
        runBlockingHF {
            let phase = await makeModel(AccessFixtures.status(tokenStored: true)).open()
            guard case let .checklist(result) = phase else { return expect(false, "expected a checklist, got \(phase)") }
            let lines = AccessChecklistPresentation(result: result).lines
            expectEqual(lines.map(\.status), [.missing, .notChecked, .notChecked, .notChecked], "only the token")
        }
    }

    suite("Opening without a token, or during a download, checks nothing") {
        MockURLProtocol.handler = { request, _ in
            expect(false, "unexpected request \(request.url!.path)")
            return ok(AccessFixtures.status())
        }
        runBlockingHF {
            expectEqual(await makeModel().open(), .step(.intro), "no token → intro")
            let running = AccessFixtures.status(state: "downloading", progress: 60, completed: true, tokenStored: true)
            expectEqual(await makeModel(running).open(), .downloading(progress: 60), "progress resumes")
        }
    }

    suite("Two Settings screens open: the second uses the running check's result (EC-11)") {
        let log = RequestLog()
        MockURLProtocol.handler = { request, body in
            log.add(request, body)
            if request.url!.path.hasSuffix("/access-check") {
                return .init(status: 409, body: Data(#"{"detail":"check_in_progress"}"#.utf8))
            }
            return ok(AccessFixtures.status(accessCheck: AccessFixtures.twoOfThree, completed: true, tokenStored: true))
        }
        runBlockingHF {
            let model = makeModel(AccessFixtures.status(completed: true, tokenStored: true))
            expectEqual(await model.open(), .checklist(AccessFixtures.decodeCheck(AccessFixtures.twoOfThree)), "checklist")
        }
        expectEqual(log.count("/access-check"), 1, "no second check")
    }
}
