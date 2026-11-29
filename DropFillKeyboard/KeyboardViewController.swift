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
            if UIPasteboard.general.changeCount != self.data.lastChangeCount { self.refresh(capture: true) }
        }
    }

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
        data = store.load()
        notice.isHidden = true
        table.isHidden = false
        titleLabel.text = data.items.isEmpty ? "저장된 기록 없음" : "클립보드 \(data.items.count)/\(ClipStore.maxItems)"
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
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 44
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
        conf.text = item.text.replacingOccurrences(of: "\n", with: " ⏎ ")
        conf.textProperties.numberOfLines = 2
        conf.textProperties.font = .systemFont(ofSize: 15)
        conf.image = item.pinned ? UIImage(systemName: "pin.fill") : nil
        conf.imageProperties.tintColor = .systemOrange
        cell.contentConfiguration = conf
        cell.backgroundColor = .clear
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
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
