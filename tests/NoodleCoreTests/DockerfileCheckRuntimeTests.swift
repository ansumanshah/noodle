import Foundation
import Testing
@testable import NoodleCore

@Suite struct DockerfileCheckRuntimeTests {
    let check = DockerfileCheckTests()

    @Test func cacheMountForPackageDownloads() throws {
        let text = "FROM python:3.12-slim\nCOPY requirements.txt .\nRUN pip install -r requirements.txt\nUSER app\n"
        let found = try check.finding(.cacheMount, text)
        #expect(found.fix?.apply(to: text)?.contains("RUN --mount=type=cache,target=/root/.cache/pip pip install") == true)
        #expect(!check.rules("FROM python:3.12-slim\nRUN pip install --no-cache-dir flask\nUSER app\n").contains(.cacheMount))
        // Go module caches hide files a later step needs, so there is advice but no one-click fix.
        let go = try check.finding(.cacheMount, "FROM golang:1.23 AS b\nRUN go mod download\nFROM scratch\nUSER 1\n")
        #expect(go.fix == nil)
        // After USER the mount at root's cache does nothing, so there is no fix to offer.
        let user = try check.finding(.cacheMount, "FROM node:22-slim\nUSER node\nRUN npm ci\n")
        #expect(user.fix == nil)
    }

    @Test func runsAsRoot() throws {
        #expect(try check.finding(.runsAsRoot, "FROM alpine:3.20\nCMD [\"sh\"]\n").line == 1)
        #expect(try check.finding(.runsAsRoot, "FROM alpine:3.20\nUSER app\nUSER root\n").line == 3)
        #expect(!check.rules("FROM alpine:3.20 AS base\nUSER app\nFROM base\n").contains(.runsAsRoot))
        #expect(!check.rules("FROM gcr.io/distroless/static:nonroot\n").contains(.runsAsRoot))
        #expect(!check.rules("FROM alpine:3.20\nUSER $APP_USER\n").contains(.runsAsRoot))
    }

    @Test func addWhereCopyIsMeant() throws {
        let text = "FROM alpine:3.20\nADD app.conf /etc/app.conf\nUSER 1\n"
        #expect(try check.finding(.addInsteadOfCopy, text).fix?.apply(to: text) == "FROM alpine:3.20\nCOPY app.conf /etc/app.conf\nUSER 1\n")
        #expect(!check.rules("FROM alpine:3.20\nADD rootfs.tar.gz /\nUSER 1\n").contains(.addInsteadOfCopy))
        // A file with no extension may be a tar that ADD unpacks, so that stays advice.
        #expect(try check.finding(.addInsteadOfCopy, "FROM alpine:3.20\nADD rootfs /\nUSER 1\n").fix == nil)
        #expect(!check.rules("FROM alpine:3.20\nADD https://example.com/x /x\nUSER 1\n").contains(.addInsteadOfCopy))
    }

    @Test func secretsInArgOrEnv() throws {
        #expect(try check.finding(.secretInBuild, "FROM alpine:3.20\nARG NPM_TOKEN\nUSER 1\n").reason.hasPrefix("NPM_TOKEN"))
        #expect(check.rules("FROM alpine:3.20\nENV A=1 DB_PASSWORD=\"x y\"\nUSER 1\n").contains(.secretInBuild))
        #expect(check.rules("FROM alpine:3.20\nENV AWS_SECRET_ACCESS_KEY abc\nUSER 1\n").contains(.secretInBuild))
        #expect(!check.rules("FROM alpine:3.20\nENV TOKEN_URL=https://x KEYBOARD=us\nUSER 1\n").contains(.secretInBuild))
    }

    @Test func shellFormCommand() throws {
        let text = "FROM node:22-slim\nUSER node\nCMD node server.js\n"
        #expect(try check.finding(.shellForm, text).fix?.apply(to: text) == "FROM node:22-slim\nUSER node\nCMD [\"node\", \"server.js\"]\n")
        let piped = try check.finding(.shellForm, "FROM alpine:3.20\nUSER 1\nCMD app | tee log\n")
        #expect(piped.fix == nil)
    }

    /// Each of these would change what the container runs, so the suggestion stays advice.
    @Test(arguments: [
        "ENTRYPOINT node server.js",
        "ENTRYPOINT [\"tini\", \"--\"]\nCMD node server.js",
        "CMD exec node server.js",
        "CMD cd /app",
        "CMD node --port=3000",
    ])
    func shellFormFixesThatWouldChangeBehaviourAreAdviceOnly(_ tail: String) throws {
        let found = try check.finding(.shellForm, "FROM node:22-slim\nUSER node\n\(tail)\n")
        #expect(found.fix == nil)
    }

    // MARK: - Parser

    @Test func continuationsCommentsAndHeredocs() {
        let text = """
        FROM alpine:3.20 AS base
        RUN apk add \\
        # a comment inside the continuation

            curl
        RUN <<EOF
        set -e
        apk add git
        EOF
        COPY <<-"CONF" /etc/app.conf
        \tkey=value
        \tCONF
        CMD ["sh"]
        """
        let parsed = DockerfileDocument(text).instructions
        #expect(parsed.map(\.keyword) == ["FROM", "RUN", "RUN", "COPY", "CMD"])
        #expect(parsed[1].arguments == "apk add curl")
        #expect(parsed[1].line == 2 && parsed[1].endLine == 5)
        #expect(parsed[2].heredocs == ["set -e\napk add git"])
        #expect(parsed[2].endLine == 9)
        #expect(parsed[3].heredocs.count == 1)
        #expect(parsed[4].line == 13)
        #expect(DockerfileDocument(text).stages.first?.name == "base")
    }

    @Test func backtickEscapeDirective() {
        let parsed = DockerfileDocument("# escape=`\nFROM mcr.microsoft.com/windows:ltsc2022\nRUN dir `\n  C:\\\n").instructions
        #expect(parsed.count == 2)
        #expect(parsed[1].arguments == "dir C:\\")
    }

    @Test func hereStringIsNotAHeredoc() {
        #expect(DockerfileDocument.heredocMarkers("cat <<<EOF").isEmpty)
        #expect(DockerfileDocument.heredocMarkers(#"echo "<<EOF" 'and <<X'"#).isEmpty)
        #expect(DockerfileDocument.heredocMarkers("python3 <<'PY'").map(\.word) == ["PY"])
    }

    @Test func shellArithmeticIsNotAHeredoc() {
        #expect(DockerfileDocument.heredocMarkers("echo $((1<<SHIFT))").isEmpty)
        #expect(DockerfileDocument.heredocMarkers("cat 3<<EOF").map(\.word) == ["EOF"])
    }

    @Test func aByteOrderMarkDoesNotHideTheFirstLine() {
        #expect(DockerfileDocument("\u{FEFF}FROM alpine:3.20\n").instructions.first?.keyword == "FROM")
    }

    @Test func fixesKeepWindowsLineEndings() {
        let fix = DockerfileFix(lines: 2...2, replacement: ["COPY a b"])
        #expect(fix.apply(to: "FROM x\r\nADD a b\r\n") == "FROM x\r\nCOPY a b\r\n")
        #expect(fix.removed(from: "FROM x\r\nADD a b\r\n") == ["ADD a b"])
        #expect(fix.apply(to: "FROM x\n") == nil)
    }

    @Test func imageReferences() {
        let image = DockerfileImage("docker.io/library/node:22@sha256:abc")
        #expect(image.officialName == "node" && image.tag == "22" && image.digest == "sha256:abc")
        #expect(DockerfileImage("ghcr.io/acme/app").officialName == nil)
        #expect(DockerfileImage("localhost:5000/app").tag == nil)
    }
}
