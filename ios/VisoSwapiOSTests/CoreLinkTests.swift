import Foundation
import Testing
import VisoSwapCore

struct CoreLinkTests {
    @Test func coreIsLinked() {
        let client = APIClient(baseURL: URL(string: "http://example.test")!, apiKey: "k")
        #expect(client.apiKey == "k")
    }
}
