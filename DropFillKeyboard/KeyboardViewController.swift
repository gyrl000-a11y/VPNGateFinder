import UIKit

/// 드랍필 클립보드 키보드: 저장된 기록을 눌러 바로 입력한다.
/// 키보드가 열릴 때(그리고 열려 있는 동안 1.5초마다) 클립보드가 바뀌었으면 새 항목으로 저장한다.
final class KeyboardViewController: UIInputViewController, UITableViewDataSource, UITableViewDelegate {
    private let store = ClipStore.makeDefault(isExtension: true)
    private var data = ClipData()
    private var timer: Timer?
    private var deleteTimer: Timer?

    private let table = UITableView(frame: .zero, style: .plain)
    private let titleLabel = UILabel()
    private let saveButton = UIButton(type: .system)
    private let notice = UILabel()
    private let globe = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        let h = view.heightAnchor.constraint(equalToConstant: 290)
        h.priority = UILayoutPriority(999)
        h.isActive = true
        buildUI()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh(capture: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self, self.ready else { return }
            // 이 키보드가 마지막으로 본 값과 비교 (자동 저장을 끄면 저장된 값이 안 바뀌어서 1.5초마다 목록을 다시 그리던 문제)
            let c = UIPasteboard.general.changeCount
            if c != self.lastSeenChange { self.refresh(capture: true) }
        }
    }

    /// 마지막으로 확인한 클립보드 changeCount
    private var lastSeenChange = -1
    /// 스크롤 중에 목록이 바뀌면 멈춘 뒤 다시 그림 (스크롤 도중 reloadData는 관성을 끊음)
    private var pendingReload = false
    private var thumbs: [UUID: UIImage] = [:]

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate(); timer = nil
        stopDelete()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        globe.isHidden = !needsInputModeSwitchKey
    }

    /// 전체 접근 허용 + 공유 폴더가 있어야 기록을 읽고 쓸 수 있음
    private var ready: Bool { hasFullAccess && store.available }

    private func refresh(capture: Bool) {
        if !hasFullAccess {
            showNotice("설정 → 일반 → 키보드 → 키보드 → DropFill Clip에서\n'전체 접근 허용'을 켜야 클립보드 기록을 쓸 수 있어요.\n기록은 기기 안에만 저장되고 밖으로 보내지 않아요.")
            return
        }
        if !store.available {
            showNotice("앱과 키보드가 저장 공간을 공유하지 못하고 있어요.\nDropFill 앱을 한 번 열었다가 다시 시도하고,\n계속되면 앱을 다시 설치해 주세요.")
            return
        }
        if capture { store.captureIfChanged() }
        lastSeenChange = UIPasteboard.general.changeCount
        let new = store.load()
        notice.isHidden = true
        table.isHidden = false
        titleLabel.text = new.items.isEmpty ? "저장된 기록 없음" : "클립보드 \(new.items.count)/\(ClipStore.maxItems)"
        let changed = new.items != data.items
        data = new
        guard changed else { return }
        if table.isDragging || table.isDecelerating { pendingReload = true } else { table.reloadData() }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { flushReload() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { flushReload() }

    private func flushReload() {
        guard pendingReload else { return }
        pendingReload = false
        table.reloadData()
    }

    private func showNotice(_ text: String) {
        notice.text = text
        notice.isHidden = false
        table.isHidden = true
        titleLabel.text = "DropFill 클립보드"
    }

    // MARK: 화면

    private func buildUI() {
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .secondaryLabel

        saveButton.setTitle("지금 클립보드 저장", for: .normal)
        saveButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        saveButton.addTarget(self, action: #selector(saveNow), for: .touchUpInside)

        let top = UIStackView(arrangedSubviews: [titleLabel, UIView(), saveButton])
        top.axis = .horizontal
        top.spacing = 8

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        // 높이를 고정: 자동 높이는 추정값과 실제가 달라 스크롤 중 내용이 튀고 끊김
        table.rowHeight = 56
        table.estimatedRowHeight = 56
        table.decelerationRate = .normal
        table.showsVerticalScrollIndicator = true
        table.register(UITableViewCell.self, forCellReuseIdentifier: "c")

        notice.numberOfLines = 0
        notice.textAlignment = .center
        notice.font = .systemFont(ofSize: 14)
        notice.textColor = .label
        notice.isHidden = true

        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        let space = key("간격", #selector(tapSpace))
        let ret = key("↵", #selector(tapReturn))
        let del = key("⌫", nil)
        del.addTarget(self, action: #selector(deleteDown), for: .touchDown)
        del.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        for b in [globe, del, ret] { b.widthAnchor.constraint(equalToConstant: 56).isActive = true }
        let bottom = UIStackView(arrangedSubviews: [globe, space, del, ret])
        bottom.axis = .horizontal
        bottom.spacing = 6
        bottom.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let middle = UIView()
        for v in [table, notice] {
            v.translatesAutoresizingMaskIntoConstraints = false
            middle.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: middle.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: middle.trailingAnchor),
                v.topAnchor.constraint(equalTo: middle.topAnchor),
                v.bottomAnchor.constraint(equalTo: middle.bottomAnchor),
            ])
        }

        let root = UIStackView(arrangedSubviews: [top, middle, bottom])
        root.axis = .vertical
        root.spacing = 6
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
        ])
    }

    private func key(_ title: String, _ action: Selector?) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 17)
        b.backgroundColor = .secondarySystemBackground
        b.layer.cornerRadius = 6
        b.setTitleColor(.label, for: .normal)
        if let a = action { b.addTarget(self, action: a, for: .touchUpInside) }
        return b
    }

    // MARK: 키

    @objc private func saveNow() {
        guard ready else { refresh(capture: false); return }
        let r = store.captureIfChanged(force: true)
        refresh(capture: false)
        if r == .skipped { titleLabel.text = "저장 안 함 (빈 값이거나 민감해 보이는 값)" }
    }

    @objc private func tapSpace() { textDocumentProxy.insertText(" ") }
    @objc private func tapReturn() { textDocumentProxy.insertText("\n") }

    @objc private func deleteDown() {
        textDocumentProxy.deleteBackward()
        deleteTimer?.invalidate()
        // 길게 누르면 계속 지움
        deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                self?.textDocumentProxy.deleteBackward()
            }
        }
    }

    @objc private func deleteUp() { stopDelete() }

    private func stopDelete() { deleteTimer?.invalidate(); deleteTimer = nil }

    // MARK: 목록

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { data.items.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "c", for: indexPath)
        let item = data.items[indexPath.row]
        var conf = cell.defaultContentConfiguration()
        // 아주 긴 글을 통째로 넣으면 줄 계산이 무거워 스크롤이 버벅임 → 앞부분만
        conf.text = item.preview
        conf.textProperties.numberOfLines = 2
        conf.textProperties.font = .systemFont(ofSize: 15)
        if item.isImage {
            conf.image = thumbnail(item) ?? UIImage(systemName: "photo")
            conf.imageProperties.maximumSize = CGSize(width: 44, height: 44)
            conf.imageProperties.cornerRadius = 6
            conf.secondaryText = item.pinned ? "고정 · 누르면 복사" : "누르면 복사 → 입력칸 길게 눌러 붙여넣기"
            conf.secondaryTextProperties.color = .secondaryLabel
            conf.secondaryTextProperties.font = .systemFont(ofSize: 11)
        } else {
            conf.image = item.pinned ? UIImage(systemName: "pin.fill") : nil
            conf.imageProperties.tintColor = .systemOrange
        }
        cell.contentConfiguration = conf
        cell.backgroundColor = .clear
        return cell
    }

    /// 작은 썸네일만 읽어서 기억 (키보드 메모리 한도가 작음)
    private func thumbnail(_ item: ClipItem) -> UIImage? {
        if let t = thumbs[item.id] { return t }
        guard let u = store.imageURL(item.thumbFile), let img = UIImage(contentsOfFile: u.path) else { return nil }
        if thumbs.count > 60 { thumbs.removeAll() }
        thumbs[item.id] = img
        return img
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = data.items[indexPath.row]
        // 키보드는 입력칸에 이미지를 직접 넣을 수 없어서 클립보드에 복사해 둠
        if item.isImage {
            store.copyToPasteboard(item)
            lastSeenChange = UIPasteboard.general.changeCount
            titleLabel.text = "이미지 복사됨 · 입력칸을 길게 눌러 붙여넣기"
            return
        }
        textDocumentProxy.insertText(data.items[indexPath.row].text)
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let item = data.items[indexPath.row]
        let del = UIContextualAction(style: .destructive, title: "삭제") { [weak self] _, _, done in
            self?.store.remove(item.id); self?.refresh(capture: false); done(true)
        }
        let pin = UIContextualAction(style: .normal, title: item.pinned ? "고정 해제" : "고정") { [weak self] _, _, done in
            self?.store.togglePin(item.id); self?.refresh(capture: false); done(true)
        }
        pin.backgroundColor = .systemOrange
        return UISwipeActionsConfiguration(actions: [del, pin])
    }
}
