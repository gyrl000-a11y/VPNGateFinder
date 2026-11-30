import UIKit
import XCTest
@testable import DropFill

/// 클립보드 기록 저장소: 50개 제한, 중복, 고정, 민감한 값 건너뛰기, 예전 데이터 읽기
final class ClipStoreTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func store() -> ClipStore { ClipStore(directory: dir, shared: false) }

    func testAddNewestFirstAndDedupe() {
        let s = store()
        XCTAssertTrue(s.add("하나"))
        XCTAssertTrue(s.add("둘"))
        XCTAssertTrue(s.add("하나"))
        let items = s.load().items
        XCTAssertEqual(items.map(\.text), ["하나", "둘"], "같은 내용은 맨 위로 올라가고 하나만 남아야 함")
    }

    func testLimitKeepsPinned() {
        let s = store()
        s.add("고정할 것")
        let pinID = s.load().items[0].id
        s.togglePin(pinID)
        for i in 0..<60 { s.add("항목 \(i)") }
        let items = s.load().items
        XCTAssertEqual(items.count, ClipStore.maxItems)
        XCTAssertTrue(items.contains { $0.id == pinID && $0.pinned }, "고정한 기록은 50개를 넘어도 남아야 함")
        XCTAssertEqual(items.first?.text, "항목 59")
        XCTAssertFalse(items.contains { $0.text == "항목 0" }, "가장 오래된 기록부터 지워져야 함")
    }

    func testSkipsEmptyAndSensitive() {
        let s = store()
        XCTAssertFalse(s.add("   \n "))
        XCTAssertFalse(s.add("4111 1111 1111 1111"), "카드번호는 저장 안 함")
        XCTAssertFalse(s.add("P123456789012"), "개인통관고유부호는 저장 안 함")
        XCTAssertTrue(s.add("010-1234-5678"), "전화번호는 카드번호가 아님")
        XCTAssertTrue(s.add("1234 5678 9012 3456"), "룬 검사에 안 맞는 숫자는 저장")
        s.update { $0.skipSensitive = false }
        XCTAssertTrue(s.add("4111 1111 1111 1111"), "설정을 끄면 저장")
    }

    func testRemoveAndClearUnpinned() {
        let s = store()
        s.add("a"); s.add("b"); s.add("c")
        let b = s.load().items.first { $0.text == "b" }!
        s.togglePin(b.id)
        let a = s.load().items.first { $0.text == "a" }!
        s.remove(a.id)
        XCTAssertEqual(s.load().items.map(\.text), ["c", "b"])
        s.clearUnpinned()
        XCTAssertEqual(s.load().items.map(\.text), ["b"])
    }

    func testPersistsAcrossInstances() {
        store().add("다시 열어도 남음")
        XCTAssertEqual(store().load().items.first?.text, "다시 열어도 남음")
    }

    func testOldOrPartialDataStillDecodes() throws {
        let old = #"{"items":[{"text":"예전 기록"}]}"#
        let d = try JSONDecoder().decode(ClipData.self, from: Data(old.utf8))
        XCTAssertEqual(d.items.first?.text, "예전 기록")
        XCTAssertTrue(d.autoSave)
        XCTAssertTrue(d.skipSensitive)
        XCTAssertFalse(d.items[0].pinned)
    }

    func testCaptureOnlyWhenPasteboardChanged() {
        let s = store()
        let pb = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pb.name) }
        pb.string = "복사한 글"
        XCTAssertEqual(s.captureIfChanged(pb), .saved)
        XCTAssertEqual(s.captureIfChanged(pb), .unchanged, "바뀌지 않았으면 다시 읽지 않음")
        pb.string = "4111111111111111"
        XCTAssertEqual(s.captureIfChanged(pb), .skipped)
        pb.setItems([["public.utf8-plain-text": "비밀번호", "org.nspasteboard.ConcealedType": "x"]])
        XCTAssertEqual(s.captureIfChanged(pb), .skipped, "숨김 표시된 값은 읽지 않음")
        XCTAssertEqual(s.load().items.map(\.text), ["복사한 글"])

        // 기록에서 골라 복사한 건 새 항목으로 다시 저장하지 않음
        s.add("두 번째")
        let first = s.load().items.first { $0.text == "복사한 글" }!
        s.copyToPasteboard(first, pb)
        XCTAssertEqual(s.captureIfChanged(pb), .unchanged)
        XCTAssertEqual(s.load().items.first?.text, "복사한 글", "골라 복사한 기록은 맨 위로")

        s.update { $0.autoSave = false }
        pb.string = "자동 저장 끔"
        XCTAssertEqual(s.captureIfChanged(pb), .off)
    }

    private func pngData() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).pngData { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
    }

    func testImageClipsSavedWithThumbnailAndDeduped() throws {
        let s = store()
        let png = pngData()
        XCTAssertTrue(s.addImage(png, type: "public.png"))
        s.add("글")
        XCTAssertTrue(s.addImage(png, type: "public.png"), "같은 이미지는 맨 위로만")
        let items = s.load().items
        XCTAssertEqual(items.count, 2)
        let img = try XCTUnwrap(items.first)
        XCTAssertTrue(img.isImage)
        XCTAssertEqual(img.byteCount, png.count)
        XCTAssertTrue(img.preview.hasPrefix("이미지"))
        let file = try XCTUnwrap(s.imageURL(img.imageFile))
        let thumb = try XCTUnwrap(s.imageURL(img.thumbFile))
        XCTAssertEqual(try Data(contentsOf: file), png, "원본 그대로 저장")
        XCTAssertNotNil(UIImage(contentsOfFile: thumb.path))
        XCTAssertLessThanOrEqual(UIImage(contentsOfFile: thumb.path)!.size.width, 180)

        // 클립보드로 다시 복사하면 이미지 데이터가 들어감
        let pb = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pb.name) }
        s.copyToPasteboard(img, pb)
        XCTAssertEqual(pb.data(forPasteboardType: "public.png"), png)
        XCTAssertEqual(s.captureIfChanged(pb), .unchanged)

        // 지우면 파일도 사라짐
        s.remove(img.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: thumb.path))
        XCTAssertFalse(s.addImage(Data(count: ClipStore.maxImageBytes + 1), type: "public.png"), "너무 큰 이미지는 저장 안 함")
    }

    func testCaptureImageFromPasteboard() {
        let s = store()
        let pb = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pb.name) }
        pb.setData(pngData(), forPasteboardType: "public.png")
        XCTAssertEqual(s.captureIfChanged(pb), .saved)
        XCTAssertTrue(s.load().items.first?.isImage == true)
    }

    func testLongTextPreviewIsShort() {
        let item = ClipItem(text: String(repeating: "가", count: 20_000))
        XCTAssertEqual(item.preview.count, 240, "목록에는 앞부분만 그려서 스크롤이 가볍게")
    }

    func testGroupCandidatesIncludeSideStoreTeamSuffix() {
        // SideStore는 번들 ID와 App Group 이름 끝에 팀 ID(대문자·숫자 10자)를 붙인다
        let c = ClipStore.groupCandidates()
        XCTAssertEqual(c.last, ClipStore.defaultGroup)
    }
}
