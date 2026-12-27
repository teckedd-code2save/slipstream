import XCTest
@testable import SlipstreamCore

final class AgentContractTests: XCTestCase {
    private let editor = AgentTool(id: "editor", name: "Editor",
                                   capabilities: Set([.open, .press, .setText]), metadata: "text editor")
    private let browser = AgentTool(id: "browser", name: "Browser",
                                    capabilities: Set([.open, .browse]), metadata: "web browser")
    private let controls = [
        AgentControl(id: 7, kind: .press, label: "Save"),
        AgentControl(id: 8, kind: .setText, label: "Notes")
    ]

    func testValidatesActionsAgainstPlatformNeutralInventory() throws {
        let plan = AgentPlan(actions: [
            .init(kind: .open, toolID: editor.id),
            .init(kind: .press, toolID: editor.id, targetID: 7)
        ])
        XCTAssertNoThrow(try AgentPlanValidator.validate(plan, tools: [editor, browser], controls: controls))
    }

    func testRejectsUnknownToolsAndUnsupportedCapabilities() {
        let unknown = AgentPlan(actions: [.init(kind: .open, toolID: "missing")])
        XCTAssertThrowsError(try AgentPlanValidator.validate(unknown, tools: [editor])) { error in
            XCTAssertEqual(error as? AgentContractError, .unknownTool("missing"))
        }

        let unsupported = AgentPlan(actions: [
            .init(kind: .press, toolID: browser.id, targetID: 1)
        ])
        XCTAssertThrowsError(try AgentPlanValidator.validate(unsupported, tools: [browser])) { error in
            XCTAssertEqual(error as? AgentContractError, .unsupportedCapability("press"))
        }
    }

    func testRejectsMismatchedTargetsAndUnexpectedFields() {
        let missing = AgentPlan(actions: [.init(kind: .press, toolID: editor.id)])
        XCTAssertThrowsError(try AgentPlanValidator.validate(missing, tools: [editor], controls: controls)) { error in
            XCTAssertEqual(error as? AgentContractError, .missingTarget)
        }

        let wrongKind = AgentPlan(actions: [
            .init(kind: .press, toolID: editor.id, targetID: 8)
        ])
        XCTAssertThrowsError(try AgentPlanValidator.validate(wrongKind, tools: [editor], controls: controls)) { error in
            XCTAssertEqual(error as? AgentContractError, .invalidControl(8))
        }

        let unexpected = AgentPlan(actions: [
            .init(kind: .open, toolID: editor.id, destination: "https://example.com")
        ])
        XCTAssertThrowsError(try AgentPlanValidator.validate(unexpected, tools: [editor])) { error in
            XCTAssertEqual(error as? AgentContractError, .invalidAction)
        }

        let blankText = AgentPlan(actions: [
            .init(kind: .setText, toolID: editor.id, targetID: 8, text: "  ")
        ])
        XCTAssertThrowsError(try AgentPlanValidator.validate(blankText, tools: [editor], controls: controls)) { error in
            XCTAssertEqual(error as? AgentContractError, .invalidText)
        }
    }

    func testBrowseDestinationMustBeCredentialFreeHTTPS() {
        for destination in ["javascript:alert(1)", "http://example.com", "https://user@example.com",
                            "https://example.com:443/docs"] {
            let plan = AgentPlan(actions: [
                .init(kind: .browse, toolID: browser.id, destination: destination)
            ])
            XCTAssertThrowsError(try AgentPlanValidator.validate(plan, tools: [browser])) { error in
                XCTAssertEqual(error as? AgentContractError, .invalidDestination)
            }
        }
        let valid = AgentPlan(actions: [
            .init(kind: .browse, toolID: browser.id, destination: "https://example.com/docs?q=swift")
        ])
        XCTAssertNoThrow(try AgentPlanValidator.validate(valid, tools: [browser]))
    }

    func testContextIsBoundedAndPlanOverflowFailsClosed() {
        let manyControls = (0..<70).map {
            AgentControl(id: $0, kind: .press, label: String(repeating: "x", count: 300))
        }
        let context = AgentContext(conversation: String(repeating: "c", count: 3000),
                                   visibleText: String(repeating: "v", count: 5000), controls: manyControls)
        XCTAssertEqual(context.conversation.count, 2400)
        XCTAssertEqual(context.visibleText.count, 4000)
        XCTAssertEqual(context.controls.count, 64)
        XCTAssertTrue(context.controls.allSatisfy { $0.label.count <= 240 })
        XCTAssertTrue(AgentContext(controls: manyControls, allowsControls: false).controls.isEmpty)

        let overflow = AgentPlan(actions: Array(
            repeating: AgentAction(kind: .open, toolID: editor.id),
            count: AgentPlan.maximumActions + 1
        ))
        XCTAssertTrue(overflow.truncated)
        XCTAssertThrowsError(try AgentPlanValidator.validate(overflow, tools: [editor])) { error in
            XCTAssertEqual(error as? AgentContractError, .tooManyActions)
        }
    }

    func testDuplicateSnapshotIDsAreRejected() {
        let duplicateTools = AgentPlan(actions: [.init(kind: .open, toolID: editor.id)])
        XCTAssertThrowsError(try AgentPlanValidator.validate(duplicateTools, tools: [editor, editor])) { error in
            XCTAssertEqual(error as? AgentContractError, .duplicateTool("editor"))
        }

        let duplicateControls = AgentPlan(actions: [
            .init(kind: .press, toolID: editor.id, targetID: 7)
        ])
        let duplicated = [controls[0], controls[0]]
        XCTAssertThrowsError(try AgentPlanValidator.validate(duplicateControls, tools: [editor], controls: duplicated)) { error in
            XCTAssertEqual(error as? AgentContractError, .duplicateControl(7))
        }
    }

    func testRuntimeRequiresApprovalBeforeExecution() async {
        let plan = AgentPlan(actions: [.init(kind: .open, toolID: editor.id)])
        let executor = RecordingExecutor(tools: [editor])
        let runtime = AgentRuntime(router: StaticRouter(result: .plan),
                                   planner: StaticPlanner(result: plan), executor: executor)
        do {
            _ = try await runtime.run(AgentContext(objective: "Open Editor"))
            XCTFail("Expected approval to be required")
        } catch {
            XCTAssertEqual(error as? AgentContractError, .approvalRequired)
        }
        XCTAssertTrue(executor.executedPlans.isEmpty)
    }

    func testRuntimeExecutesOnlyAfterApproval() async throws {
        let plan = AgentPlan(actions: [.init(kind: .open, toolID: editor.id)])
        let executor = RecordingExecutor(tools: [editor])
        let runtime = AgentRuntime(router: StaticRouter(result: .plan),
                                   planner: StaticPlanner(result: plan), executor: executor)
        let result = try await runtime.run(AgentContext(objective: "Open Editor"), approval: .granted)
        guard case .executed(let execution) = result else {
            return XCTFail("Expected an execution result")
        }
        XCTAssertEqual(execution.evidence, .verifiedText)
        XCTAssertEqual(executor.executedPlans.count, 1)
        XCTAssertEqual(executor.receivedObjectives, ["Open Editor"])
    }

    func testRuntimeRejectsOverlongObjectiveBeforeRouting() async {
        let plan = AgentPlan(actions: [.init(kind: .open, toolID: editor.id)])
        let executor = RecordingExecutor(tools: [editor])
        let runtime = AgentRuntime(router: StaticRouter(result: .plan),
                                   planner: StaticPlanner(result: plan), executor: executor)
        let request = AgentContext(objective: String(
            repeating: "x", count: AgentContext.maximumObjectiveBytes + 1
        ))
        do {
            _ = try await runtime.run(request)
            XCTFail("Expected the objective bound to be enforced")
        } catch {
            XCTAssertEqual(error as? AgentContractError, .invalidObjective)
        }
        XCTAssertTrue(executor.executedPlans.isEmpty)
    }
}

private struct StaticRouter: AgentRouting {
    let result: AgentRoute
    func route(_ request: AgentContext) async throws -> AgentRoute { result }
}

private struct StaticPlanner: AgentPlanning {
    let result: AgentPlan
    func plan(_ request: AgentContext, tools: [AgentTool]) async throws -> AgentPlan { result }
}

private final class RecordingExecutor: AgentExecutor {
    var platform: AgentPlatform { .macOS }
    var capabilities: Set<AgentCapability> { [.accessibility] }
    let tools: [AgentTool]
    private(set) var executedPlans: [AgentPlan] = []
    private(set) var receivedObjectives: [String] = []

    init(tools: [AgentTool]) { self.tools = tools }

    func discoverTools() async throws -> [AgentTool] { tools }

    func execute(_ plan: AgentPlan, request: AgentContext, approval: AgentApproval) async throws -> AgentExecutionResult {
        executedPlans.append(plan)
        receivedObjectives.append(request.objective)
        return AgentExecutionResult(summary: "done", evidence: .verifiedText)
    }
}
