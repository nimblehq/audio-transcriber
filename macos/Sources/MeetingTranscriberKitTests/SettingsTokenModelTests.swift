import Foundation
import MeetingTranscriberKit

private func runBlockingS(_ operation: @escaping () async -> Void) {
    let semaphore = DispatchSemaphore(value: 0)
    Task { await operation(); semaphore.signal() }
    semaphore.wait()
}

private func ok(_ json: String) -> MockURLProtocol.Stub { .init(status: 200, body: Data(json.utf8)) }

/// Settings is only reachable once provisioning is complete, so every status here is.
private func status(token: Bool, state: String = "completed", progress: Int = 100, error: String? = nil,
                    failure: String? = nil, accessCheck: String? = nil) -> String {
    AccessFixtures.status(state: state, progress: progress, error: error, failure: failure,
                          accessCheck: accessCheck, completed: true, tokenStored: token)
}

private func settings(_ json: String) -> SettingsTokenModel {
    let client = APIClient(baseURL: URL(string: "http://127.0.0.1:9998")!, session: MockURLProtocol.makeSession())
    return SettingsTokenModel(setup: HuggingFaceSetupModel(client: client, initial: AccessFixtures.decodeStatus(json),
                                                           pollInterval: 1_000_000, maxPolls: 50))
}

/// Answer the access check with `check`; every other call reports a stored token.
private func serve(check: String, afterDownload: String = status(token: true)) {
    MockURLProtocol.handler = { request, _ in
        let path = request.url!.path
        if path.hasSuffix("/access-check") { return ok(check) }
        if path.hasSuffix("/models") { return ok(status(token: true, state: "downloading", progress: 5)) }
        return ok(afterDownload)
    }
}

func runSettingsTokenModelTests() {
    suite("Settings without a token is idle and off; Set up opens the wizard's steps (#161 AC-1, BR-18)") {
        let model = settings(status(token: false))
        expectEqual(model.phase, .idle(.off), "idle, off")
        model.beginSetup()
        expectEqual(model.phase, .setup, "the flow is shown")
        var walked = [model.setup.phase]
        for _ in 1..<GuidedStep.allCases.count { walked.append(model.setup.next()) }
        expectEqual(walked, GuidedStep.allCases.map { HuggingFaceSetupPhase.step($0) }, "same steps, same order")
        model.leaveSetup()
        expectEqual(model.phase, .idle(.off), "Cancel on a step → still off")
    }

    suite("Skip, then add a token in Settings: check, download, on (#161 AC-2, EC-12)") {
        serve(check: AccessFixtures.allGranted)
        runBlockingS {
            let model = settings(status(token: false))
            model.beginSetup()
            expectEqual(await model.setup.submit(token: "hf_abc"), .downloading(progress: 5),
                        "the download shows although provisioning was already complete")
            expectEqual(await model.setup.refresh(), .completed(diarizationAvailable: true), "download done")
            model.leaveSetup()
            expectEqual(model.phase, .idle(.on), "on")
        }
    }

    suite("Settings with a stored token opens on the access check (#161 AC-5)") {
        serve(check: AccessFixtures.invalidToken)
        runBlockingS {
            let model = settings(status(token: true))
            expectEqual(model.phase, .setup, "the flow is shown")
            expectEqual(model.setup.phase, .checking, "checking at once")
            expectEqual(await model.setup.open(), .checklist(AccessFixtures.decodeCheck(AccessFixtures.invalidToken)),
                        "revoked token → checklist")
            model.leaveSetup()
            expectEqual(model.phase, .idle(.needsAttention), "Cancel → needs attention, not on")
        }
    }

    suite("Settings never calls an offline check a problem with the setup") {
        serve(check: AccessFixtures.unreachable)
        runBlockingS {
            let model = settings(status(token: true))
            _ = await model.setup.open()
            model.leaveSetup()
            expectEqual(model.phase, .idle(.unverified), "offline → not verified")
        }
    }

    suite("A failed model download leaves Settings in need of attention") {
        serve(check: AccessFixtures.allGranted,
              afterDownload: status(token: true, state: "failed", error: "disk full", failure: "other"))
        runBlockingS {
            let model = settings(status(token: true))
            _ = await model.setup.open()
            expectEqual(await model.setup.refresh(), .failed(message: "disk full"), "the failure is shown")
            model.leaveSetup()
            expectEqual(model.phase, .idle(.needsAttention), "not on: the models are not there")
        }
    }

    suite("Retry after a failed save sends the same token again") {
        var saves: [String] = []
        let log = NSLock()
        MockURLProtocol.handler = { request, body in
            let path = request.url!.path
            if path.hasSuffix("/provisioning/token") {
                let attempt = log.withLock { saves.append(String(data: body, encoding: .utf8)!); return saves.count }
                return attempt == 1 ? .init(status: 500, body: Data("{}".utf8)) : ok(status(token: true))
            }
            return ok(path.hasSuffix("/access-check")
                ? AccessFixtures.allGranted : status(token: true, state: "downloading", progress: 5))
        }
        runBlockingS {
            let model = settings(status(token: false))
            model.beginSetup()
            let failed = await model.setup.submit(token: "hf_new")
            if case .failed = failed {} else { expect(false, "expected failed, got \(failed)") }
            expectEqual(model.setup.failedAction, .saveToken, "the save failed")
            expectEqual(await model.setup.retry(), .downloading(progress: 5), "saved, checked, downloading")
        }
        expectEqual(saves.count, 2, "saved again")
        expect(saves.allSatisfy { $0.contains("\"hf_token\":\"hf_new\"") }, "with the same token")
    }

    suite("A check that could not run is not a problem with the setup") {
        MockURLProtocol.handler = { _, _ in .init(status: 500, body: Data("{}".utf8)) }
        runBlockingS {
            let model = settings(status(token: true))
            _ = await model.setup.open()
            expectEqual(model.setup.failedAction, .check, "the check failed")
            model.leaveSetup()
            expectEqual(model.phase, .idle(.unverified), "not verified")
            serve(check: AccessFixtures.twoOfThree)
            expectEqual(await model.setup.retry(), .checklist(AccessFixtures.decodeCheck(AccessFixtures.twoOfThree)),
                        "Retry runs the check, not the download")
        }
    }

    suite("Change token opens the token step; Cancel sends nothing and keeps the status") {
        serve(check: AccessFixtures.twoOfThree)
        runBlockingS {
            let model = settings(status(token: true))
            _ = await model.setup.open()
            model.leaveSetup()
            MockURLProtocol.handler = { _, _ in
                expect(false, "Cancel must not call the service")
                return ok(status(token: true))
            }
            model.changeToken()
            expectEqual(model.setup.phase, .step(.pasteToken), "token field")
            expectEqual(model.setup.back(), .step(.createToken), "the other steps are one Back away")
            model.leaveSetup()
            expectEqual(model.phase, .idle(.needsAttention), "status unchanged")
            expect(model.setup.tokenStored, "token kept")
        }
    }

    suite("Check access runs the check again") {
        serve(check: AccessFixtures.twoOfThree)
        runBlockingS {
            let model = settings(status(token: true))
            _ = await model.setup.open()
            model.leaveSetup()
            model.checkAccess()
            expectEqual(model.phase, .setup, "the flow is shown")
            expectEqual(model.setup.phase, .checking, "checking")
            serve(check: AccessFixtures.allGranted)
            expectEqual(await model.setup.open(), .downloading(progress: 5), "fixed → download starts")
        }
    }

    suite("Remove token clears it and downloads nothing") {
        MockURLProtocol.handler = { request, body in
            expect(request.url!.path.hasSuffix("/provisioning/token"), "only the token call")
            expect(String(data: body, encoding: .utf8)!.contains("\"hf_token\":\"\""), "posts an empty token")
            return ok(status(token: false))
        }
        runBlockingS {
            let model = settings(status(token: true))
            expectEqual(await model.removeToken(), .idle(.off), "off")
            expect(!model.setup.tokenStored, "no token stored")
            model.beginSetup()
            expectEqual(model.setup.phase, .step(.intro), "can be set up again")
        }
    }

    suite("A failed removal says so and keeps the token") {
        MockURLProtocol.handler = nil // forces a transport error
        runBlockingS {
            let model = settings(status(token: true))
            let phase = await model.removeToken()
            if case .failed = phase {} else { expect(false, "expected failed, got \(phase)") }
            expect(model.setup.tokenStored, "token still stored")
            model.dismissFailure()
            expectEqual(model.phase, .idle(.unverified), "back to the status")
        }
    }
}
