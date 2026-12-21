import Foundation
import Testing
@testable import NoodleCore

/// One fixture per rule, plus a clean file that yields nothing.
@Suite struct DockerfileCheckTests {
    static let ignore = ".git\nnode_modules\n"

    func rules(_ text: String, dockerignore: String? = ignore) -> [DockerfileRule] {
        DockerfileCheck.run(text, dockerignore: dockerignore).map(\.rule)
    }

    func finding(_ rule: DockerfileRule, _ text: String, dockerignore: String? = ignore) throws -> DockerfileFinding {
        try #require(DockerfileCheck.run(text, dockerignore: dockerignore).first { $0.rule == rule })
    }

    static let clean = """
    # syntax=docker/dockerfile:1
    FROM golang:1.23 AS build
    WORKDIR /src
    COPY go.mod go.sum ./
    RUN --mount=type=cache,target=/go/pkg/mod go mod download
    COPY . .
    RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \\
        go build -o /out/app ./cmd/app

    FROM debian:bookworm-slim
    RUN apt-get update \\
        && apt-get install -y --no-install-recommends ca-certificates \\
        && rm -rf /var/lib/apt/lists/*
    COPY --from=build /out/app /usr/local/bin/app
    USER 10001
    ENTRYPOINT ["/usr/local/bin/app"]
    """

    @Test func aCleanFileYieldsNothing() {
        #expect(DockerfileCheck.run(Self.clean, dockerignore: ".git\n").isEmpty)
    }

    @Test func noFromSaysNothing() {
        #expect(DockerfileCheck.run("# just a comment\nRUN echo hi\n", dockerignore: nil).isEmpty)
    }

    @Test func unpinnedBase() throws {
        let found = try finding(.unpinnedBase, "FROM node\nUSER node\nCMD [\"node\"]\n")
        #expect(found.line == 1)
        #expect(rules("FROM alpine:latest\nUSER app\n").contains(.unpinnedBase))
        // Digests, scratch, variables and earlier stages are pinned or unknown.
        #expect(!rules("FROM alpine@sha256:abc\nUSER app\n").contains(.unpinnedBase))
        #expect(!rules("FROM scratch\nUSER 1\n").contains(.unpinnedBase))
        #expect(!rules("ARG BASE\nFROM $BASE\nUSER 1\n").contains(.unpinnedBase))
        #expect(!rules("FROM alpine:3.20 AS a\nFROM a\nUSER 1\n").contains(.unpinnedBase))
        #expect(!rules("FROM localhost:5000/app\nUSER 1\n").isEmpty)
    }

    @Test func largeBaseIsAdviceOnly() throws {
        #expect(try finding(.largeBase, "FROM python:3.12\nUSER app\n").fix == nil)
        // Even in a runtime stage: slim images can lack packages the app loads at run time.
        let found = try finding(.largeBase, "FROM node:22 AS build\nRUN echo\nFROM node:22 AS run\nUSER node\n")
        #expect(found.line == 3 && found.fix == nil)
        #expect(!rules("FROM node:22-alpine\nUSER node\n").contains(.largeBase))
    }

    @Test func copyBeforeInstall() throws {
        let text = "FROM node:22-slim\nWORKDIR /app\nCOPY . .\nRUN --mount=type=cache,target=/root/.npm npm ci\nUSER node\n"
        let found = try finding(.copyBeforeInstall, text)
        #expect(found.line == 3)
        #expect(found.reason.contains("package.json"))
        let ordered = "FROM node:22-slim\nCOPY package.json package-lock.json ./\nRUN --mount=type=cache,target=/root/.npm npm ci\nCOPY . .\nUSER node\n"
        #expect(!rules(ordered).contains(.copyBeforeInstall))
    }

    @Test func aptWithoutCleanupOrNoRecommends() throws {
        let text = "FROM debian:12-slim\nRUN apt-get update && apt-get install -y curl\nUSER 1\n"
        // Advice only: dropping recommended packages can remove ca-certificates and break HTTPS.
        #expect(try finding(.installRecommends, text).fix == nil)
        let cleanup = try finding(.packageCleanup, text)
        #expect(cleanup.fix?.apply(to: text)?.contains("curl && rm -rf /var/lib/apt/lists/*\n") == true)
    }

    @Test func listsStayWhenALaterInstallNeedsThem() throws {
        let later = "FROM debian:12-slim AS base\nRUN apt-get update && apt-get install -y curl\nFROM base\nRUN apt-get install -y git\nUSER 1\n"
        #expect(try finding(.packageCleanup, later).fix == nil)
        let refreshed = "FROM debian:12-slim\nRUN apt-get update && apt-get install -y curl\nRUN apt-get update && apt-get install -y git\nUSER 1\n"
        #expect(try finding(.packageCleanup, refreshed).fix != nil)
        let apk = "FROM alpine:3.20\nRUN apk add curl\nRUN apk add git\nUSER 1\n"
        #expect(try finding(.packageCleanup, apk).fix == nil)
    }

    @Test func apkAndDnfCleanup() throws {
        let apk = "FROM alpine:3.20\nRUN apk add curl\nUSER 1\n"
        #expect(try finding(.packageCleanup, apk).fix?.apply(to: apk) == "FROM alpine:3.20\nRUN apk add --no-cache curl\nUSER 1\n")
        let dnf = "FROM fedora:41\nRUN dnf install -y git\nUSER 1\n"
        #expect(try finding(.packageCleanup, dnf).fix?.apply(to: dnf)?.contains("git && dnf clean all") == true)
    }

    @Test func installsSplitAcrossLayers() throws {
        let text = "FROM alpine:3.20\nRUN apk add --no-cache curl\nRUN apk add --no-cache git\nUSER 1\n"
        #expect(try finding(.splitInstall, text).line == 3)
    }

    @Test func updateAloneMergesIntoTheNextInstall() throws {
        let text = """
        FROM debian:12-slim
        RUN apt-get update
        # tools
        RUN apt-get install -y --no-install-recommends curl && rm -rf /var/lib/apt/lists/*
        USER 1
        """
        let found = try finding(.updateAlone, text)
        #expect(found.line == 2)
        #expect(found.fix?.apply(to: text) == """
        FROM debian:12-slim
        # tools
        RUN apt-get update && apt-get install -y --no-install-recommends curl && rm -rf /var/lib/apt/lists/*
        USER 1
        """)
    }

    @Test func dockerignoreMissingOrLeaky() throws {
        let text = "FROM node:22-slim\nRUN --mount=type=cache,target=/root/.npm npm ci\nUSER node\n"
        let missing = try finding(.dockerignore, text, dockerignore: nil)
        #expect(missing.line == nil)
        #expect(missing.fix?.file == .dockerignore)
        #expect(missing.fix?.apply(to: "") == ".git\nnode_modules\n")
        let leaky = try finding(.dockerignore, text, dockerignore: "dist\n.git/\n")
        #expect(leaky.fix?.replacement == ["node_modules"])
        #expect(!rules(text, dockerignore: "*\n!src\n").contains(.dockerignore))
        #expect(rules(text, dockerignore: ".git\nnode_modules\n!node_modules\n").contains(.dockerignore))
        // node_modules matters only when the build installs it.
        #expect(!rules("FROM alpine:3.20\nUSER 1\n", dockerignore: "/.git\n").contains(.dockerignore))
        #expect(!rules("FROM node:22-slim\nCOPY . .\nUSER node\n", dockerignore: ".git\n").contains(.dockerignore))
    }

    @Test func gitVersioningKeepsDotGitAsAdvice() throws {
        let text = "FROM python:3.12-slim\nRUN pip install --no-cache-dir setuptools-scm\nUSER app\n"
        let found = try finding(.dockerignore, text, dockerignore: nil)
        #expect(found.fix == nil && found.reason.contains(".git"))
    }

    @Test func updateMergeOnlyAcrossBlankOrCommentLines() throws {
        let user = "FROM debian:12-slim\nRUN apt-get update\nUSER app\nRUN apt-get install -y curl\n"
        #expect(try finding(.updateAlone, user).fix == nil)
        let swallow = "FROM debian:12-slim\nRUN apt-get update\nRUN apt-get install -y curl || true\nUSER 1\n"
        #expect(try finding(.updateAlone, swallow).fix == nil)
    }

    @Test func singleStageCompiledLanguage() throws {
        #expect(try finding(.singleStage, "FROM golang:1.23\nCOPY . .\nRUN go build -o /app\nUSER 1\n").line == 1)
        #expect(rules("FROM alpine:3.20\nRUN cargo build --release\nUSER 1\n").contains(.singleStage))
        #expect(!rules("FROM alpine:3.20\nUSER 1\n").contains(.singleStage))
    }
}
