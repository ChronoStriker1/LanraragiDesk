import Foundation
import WebKit
import XCTest
@testable import LanraragiDesk

@MainActor
final class StatisticsCloudTests: XCTestCase {
    func testTemplateUsesRelativeAssetPathsThatPreserveServerSubpath() {
        XCTAssertTrue(StatisticsCloudHTML.template.contains("href=\"css/vendor/jqcloud.min.css\""))
        XCTAssertTrue(StatisticsCloudHTML.template.contains("src=\"js/vendor/jquery.min.js\""))
        XCTAssertTrue(StatisticsCloudHTML.template.contains("src=\"js/vendor/jqcloud.min.js\""))
        XCTAssertFalse(StatisticsCloudHTML.template.contains("href=\"/css/vendor/"))
        XCTAssertFalse(StatisticsCloudHTML.template.contains("src=\"/js/vendor/"))

        let base = StatisticsCloudHTML.normalizedBaseURL(URL(string: "https://host.example/lrr")!)
        let resolvedJS = URL(string: "js/vendor/jquery.min.js", relativeTo: base)?.absoluteURL
        let resolvedCSS = URL(string: "css/vendor/jqcloud.min.css", relativeTo: base)?.absoluteURL
        XCTAssertEqual(resolvedJS?.absoluteString, "https://host.example/lrr/js/vendor/jquery.min.js")
        XCTAssertEqual(resolvedCSS?.absoluteString, "https://host.example/lrr/css/vendor/jqcloud.min.css")
    }

    func testCloudFallbackRendersAndHandlesClicksWithoutJQuery() async throws {
        let handler = TagTapRecorder()
        let config = WKWebViewConfiguration()
        config.userContentController.add(handler, name: "tagTap")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        defer {
            config.userContentController.removeScriptMessageHandler(forName: "tagTap")
        }

        let navDelegate = NavigationWaiter()
        webView.navigationDelegate = navDelegate
        webView.loadHTMLString(StatisticsCloudHTML.template, baseURL: nil)
        await navDelegate.waitForFinish()

        let payload = #"[{"token":"artist:alice","text":"artist:alice","namespace":"artist","weight":5}]"#
        let base64 = Data(payload.utf8).base64EncodedString()

        _ = try await webView.evaluateJavaScript("window.renderCloudFromBase64('\(base64)');")
        let renderedText = try await webView.evaluateJavaScript(
            "document.querySelector('#tagCloud .jqcloud-word')?.textContent"
        ) as? String
        XCTAssertEqual(renderedText, "artist:alice")

        _ = try await webView.evaluateJavaScript(
            "document.querySelector('#tagCloud .jqcloud-word').click();"
        )
        let tapped = await handler.waitForFirstTap()
        XCTAssertEqual(tapped, "artist:alice")
    }

    func testCloudDecodesUTF8NonASCIITagsWithoutMojibake() async throws {
        let handler = TagTapRecorder()
        let config = WKWebViewConfiguration()
        config.userContentController.add(handler, name: "tagTap")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        defer {
            config.userContentController.removeScriptMessageHandler(forName: "tagTap")
        }

        let navDelegate = NavigationWaiter()
        webView.navigationDelegate = navDelegate
        webView.loadHTMLString(StatisticsCloudHTML.template, baseURL: nil)
        await navDelegate.waitForFinish()

        let payload = #"[{"token":"series:pokémon","text":"series:pokémon","namespace":"series","weight":8},{"token":"character:霊夢","text":"character:霊夢","namespace":"character","weight":6}]"#
        let base64 = Data(payload.utf8).base64EncodedString()

        _ = try await webView.evaluateJavaScript("window.renderCloudFromBase64('\(base64)');")
        let texts = try await webView.evaluateJavaScript(
            "Array.from(document.querySelectorAll('#tagCloud .jqcloud-word')).map(e => e.textContent)"
        ) as? [String]
        XCTAssertEqual(texts, ["series:pokémon", "character:霊夢"])

        _ = try await webView.evaluateJavaScript(
            "document.querySelectorAll('#tagCloud .jqcloud-word')[1].click();"
        )
        let tapped = await handler.waitForFirstTap()
        XCTAssertEqual(tapped, "character:霊夢")
    }
}

@MainActor
private final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var finished = false
    private var continuation: CheckedContinuation<Void, Never>?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished = true
        continuation?.resume()
        continuation = nil
    }

    func waitForFinish() async {
        if finished { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }
}

@MainActor
private final class TagTapRecorder: NSObject, WKScriptMessageHandler {
    private var received: String?
    private var continuation: CheckedContinuation<String, Never>?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let token = message.body as? String else { return }
        received = token
        continuation?.resume(returning: token)
        continuation = nil
    }

    func waitForFirstTap() async -> String {
        if let received { return received }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }
}
