import MobileCoreServices
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
  private struct ResolvedType {
    enum Kind {
      case image
      case pdf
      case fileURL
      case url
      case text
      case file
    }

    let identifier: String
    let kind: Kind
  }

  private final class BatchState {
    let id = UUID().uuidString
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
      lock.lock()
      defer { lock.unlock() }
      return cancelled
    }

    func cancel() {
      lock.lock()
      cancelled = true
      lock.unlock()
    }
  }

  private final class ImportResults {
    private let lock = NSLock()
    private var successCount = 0
    private var failureCount = 0
    private var firstError: Error?

    func record(_ result: Result<Void, Error>) {
      lock.lock()
      defer { lock.unlock() }
      switch result {
      case .success:
        successCount += 1
      case .failure(let error):
        failureCount += 1
        if firstError == nil { firstError = error }
      }
    }

    var snapshot: (successCount: Int, failureCount: Int, firstError: Error?) {
      lock.lock()
      defer { lock.unlock() }
      return (successCount, failureCount, firstError)
    }
  }

  private enum ShareError: LocalizedError {
    case noAttachments
    case unsupportedType
    case couldNotLoad
    case cancelled

    var errorDescription: String? {
      switch self {
      case .noAttachments:
        return "追加できる内容が見つかりませんでした。"
      case .unsupportedType:
        return "この形式はプリントノートに追加できません。"
      case .couldNotLoad:
        return "共有された内容を読み込めませんでした。"
      case .cancelled:
        return "追加をキャンセルしました。"
      }
    }
  }

  private let navigationBar = UINavigationBar()
  private let newNoteTitleContainer = UIView()
  private let newNoteTitleLabel = UILabel()
  private let newNoteTitleField = UITextField()
  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private let activityIndicator = UIActivityIndicatorView(style: .medium)
  private let navigationItemModel = UINavigationItem(title: "プリントノートに追加")

  private var store: PrintNoteSharedStore?
  private var storeError: Error?
  private var recentNotes: [PrintNoteRecentNoteSnapshot] = []
  private var selectedRow = 0
  private var activeBatch: BatchState?

  override func viewDidLoad() {
    super.viewDidLoad()
    configureStore()
    configureUI()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if let storeError {
      presentError(storeError)
      self.storeError = nil
    }
  }

  private func configureStore() {
    do {
      let store = try PrintNoteSharedStore()
      self.store = store
      recentNotes = Array(store.widgetSnapshot().recentNotes.prefix(8))
    } catch {
      storeError = error
    }
  }

  private func configureUI() {
    view.backgroundColor = .systemGroupedBackground
    preferredContentSize = CGSize(width: 420, height: 500)

    navigationBar.translatesAutoresizingMaskIntoConstraints = false
    navigationBar.prefersLargeTitles = false
    navigationBar.items = [navigationItemModel]
    navigationItemModel.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .cancel,
      target: self,
      action: #selector(cancel)
    )
    navigationItemModel.rightBarButtonItem = UIBarButtonItem(
      title: "追加",
      style: .done,
      target: self,
      action: #selector(addItems)
    )
    navigationItemModel.rightBarButtonItem?.isEnabled = store != nil

    newNoteTitleContainer.translatesAutoresizingMaskIntoConstraints = false
    newNoteTitleContainer.backgroundColor = .secondarySystemGroupedBackground
    newNoteTitleContainer.layer.cornerRadius = 12

    newNoteTitleLabel.translatesAutoresizingMaskIntoConstraints = false
    newNoteTitleLabel.text = "新しいノートのタイトル（任意）"
    newNoteTitleLabel.font = .preferredFont(forTextStyle: .caption1)
    newNoteTitleLabel.textColor = .secondaryLabel

    newNoteTitleField.translatesAutoresizingMaskIntoConstraints = false
    newNoteTitleField.placeholder = "例：数学のプリント"
    newNoteTitleField.borderStyle = .none
    newNoteTitleField.clearButtonMode = .whileEditing
    newNoteTitleField.returnKeyType = .done
    newNoteTitleField.autocapitalizationType = .sentences
    newNoteTitleField.accessibilityLabel = "新しいノートのタイトル"
    newNoteTitleField.addTarget(
      self,
      action: #selector(titleEditingDidEnd),
      for: .editingDidEndOnExit
    )
    newNoteTitleContainer.addSubview(newNoteTitleLabel)
    newNoteTitleContainer.addSubview(newNoteTitleField)

    tableView.translatesAutoresizingMaskIntoConstraints = false
    tableView.dataSource = self
    tableView.delegate = self
    tableView.rowHeight = UITableView.automaticDimension
    tableView.estimatedRowHeight = 58
    tableView.accessibilityLabel = "追加先"

    let footer = UILabel()
    footer.text = "共有した内容は、選んだノートへ安全にコピーされます。"
    footer.textColor = .secondaryLabel
    footer.font = .preferredFont(forTextStyle: .footnote)
    footer.numberOfLines = 0
    footer.textAlignment = .center
    footer.frame = CGRect(x: 0, y: 0, width: 1, height: 54)
    tableView.tableFooterView = footer

    activityIndicator.translatesAutoresizingMaskIntoConstraints = false
    activityIndicator.hidesWhenStopped = true

    view.addSubview(navigationBar)
    view.addSubview(newNoteTitleContainer)
    view.addSubview(tableView)
    view.addSubview(activityIndicator)

    NSLayoutConstraint.activate([
      navigationBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      navigationBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      navigationBar.topAnchor.constraint(equalTo: view.topAnchor),
      newNoteTitleContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      newNoteTitleContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
      newNoteTitleContainer.topAnchor.constraint(equalTo: navigationBar.bottomAnchor, constant: 10),
      newNoteTitleContainer.heightAnchor.constraint(equalToConstant: 72),
      newNoteTitleLabel.leadingAnchor.constraint(equalTo: newNoteTitleContainer.leadingAnchor, constant: 14),
      newNoteTitleLabel.trailingAnchor.constraint(equalTo: newNoteTitleContainer.trailingAnchor, constant: -14),
      newNoteTitleLabel.topAnchor.constraint(equalTo: newNoteTitleContainer.topAnchor, constant: 9),
      newNoteTitleField.leadingAnchor.constraint(equalTo: newNoteTitleContainer.leadingAnchor, constant: 14),
      newNoteTitleField.trailingAnchor.constraint(equalTo: newNoteTitleContainer.trailingAnchor, constant: -14),
      newNoteTitleField.topAnchor.constraint(equalTo: newNoteTitleLabel.bottomAnchor, constant: 3),
      newNoteTitleField.bottomAnchor.constraint(equalTo: newNoteTitleContainer.bottomAnchor, constant: -7),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.topAnchor.constraint(equalTo: newNoteTitleContainer.bottomAnchor, constant: 2),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      activityIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      activityIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor),
    ])
    updateNewNoteTitleAvailability()
  }

  @objc private func titleEditingDidEnd() {
    newNoteTitleField.resignFirstResponder()
  }

  @objc private func addItems() {
    guard activeBatch == nil, let store else { return }
    newNoteTitleField.resignFirstResponder()
    let providers = flattenedProviders()
    guard !providers.isEmpty else {
      presentError(ShareError.noAttachments)
      return
    }

    let batch = BatchState()
    activeBatch = batch
    setBusy(true)

    let destination = selectedDestination()
    let group = DispatchGroup()
    let results = ImportResults()

    for (index, provider) in providers.enumerated() {
      group.enter()
      loadAndStage(
        provider: provider,
        index: index,
        batch: batch,
        destination: destination,
        store: store
      ) { result in
        results.record(result)
        group.leave()
      }
    }

    group.notify(queue: .main) { [weak self] in
      self?.finishImport(batch: batch, results: results, store: store)
    }
  }

  @objc private func cancel() {
    if let batch = activeBatch {
      batch.cancel()
      try? store?.cleanup(batchId: batch.id)
    }
    cancelExtensionRequest()
  }

  private func cancelExtensionRequest() {
    let error = NSError(
      domain: "com.kokitezuka.printnote.share",
      code: NSUserCancelledError,
      userInfo: [NSLocalizedDescriptionKey: ShareError.cancelled.localizedDescription]
    )
    extensionContext?.cancelRequest(withError: error)
  }

  private func finishImport(
    batch: BatchState,
    results: ImportResults,
    store: PrintNoteSharedStore
  ) {
    guard activeBatch === batch else { return }
    if batch.isCancelled {
      try? store.cleanup(batchId: batch.id)
      return
    }

    let result = results.snapshot
    guard result.successCount > 0 else {
      try? store.cleanup(batchId: batch.id)
      activeBatch = nil
      setBusy(false)
      presentError(result.firstError ?? ShareError.couldNotLoad)
      return
    }

    if result.failureCount > 0 {
      presentPartialSuccess(
        batch: batch,
        store: store,
        successCount: result.successCount,
        failureCount: result.failureCount,
        firstError: result.firstError
      )
      return
    }

    openImportedBatch(batch)
  }

  private func presentPartialSuccess(
    batch: BatchState,
    store: PrintNoteSharedStore,
    successCount: Int,
    failureCount: Int,
    firstError: Error?
  ) {
    var message = "\(successCount)件を読み込みましたが、\(failureCount)件は追加できませんでした。成功した項目だけを追加しますか？"
    if let reason = firstError?.localizedDescription, !reason.isEmpty {
      message += "\n\n理由：\(reason)"
    }
    let alert = UIAlertController(
      title: "一部を追加できませんでした",
      message: message,
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) {
      [weak self] _ in
      batch.cancel()
      try? store.cleanup(batchId: batch.id)
      self?.activeBatch = nil
      self?.cancelExtensionRequest()
    })
    alert.addAction(UIAlertAction(title: "成功分を追加", style: .default) {
      [weak self] _ in
      self?.openImportedBatch(batch)
    })
    present(alert, animated: true)
  }

  private func openImportedBatch(_ batch: BatchState) {

    var components = URLComponents()
    components.scheme = PrintNoteIntegration.urlScheme
    components.host = "shared-items"
    components.queryItems = [URLQueryItem(name: "batchId", value: batch.id)]

    guard let url = components.url else {
      completeExtensionRequest()
      return
    }
    // 共有シートの拡張では extensionContext.open が働かない(ウィジェット用)。
    // 応答の連鎖をたどって UIApplication を見つけ、アプリを開く。
    // 開けなくても受け箱に残るので、次にアプリを開いたときに取り込まれる。
    openHostApp(url)
    completeExtensionRequest()
  }

  private func openHostApp(_ url: URL) {
    var responder: UIResponder? = self
    while let current = responder {
      if let application = current as? UIApplication {
        application.open(url, options: [:], completionHandler: nil)
        return
      }
      responder = current.next
    }
  }

  private func completeExtensionRequest() {
    activeBatch = nil
    extensionContext?.completeRequest(returningItems: nil)
  }

  private func setBusy(_ busy: Bool) {
    tableView.isUserInteractionEnabled = !busy
    navigationItemModel.leftBarButtonItem?.isEnabled = !busy
    navigationItemModel.rightBarButtonItem?.isEnabled = !busy && store != nil
    if busy {
      activityIndicator.startAnimating()
    } else {
      activityIndicator.stopAnimating()
    }
    updateNewNoteTitleAvailability()
  }

  private func flattenedProviders() -> [NSItemProvider] {
    let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
    let all = items.flatMap { $0.attachments ?? [] }
    // Safari などは PDF・画像と一緒にページの URL も渡してくる。ファイルがあるときは、
    // URL・文字を別のページにしない(Goodnotes と同じく、ファイルだけを取り込む)。
    let hasFile = all.contains { provider in
      guard let kind = resolveType(for: provider)?.kind else { return false }
      return [.pdf, .image, .file, .fileURL].contains(kind)
    }
    guard hasFile else { return all }
    return all.filter { provider in
      guard let kind = resolveType(for: provider)?.kind else { return false }
      return kind != .url && kind != .text
    }
  }

  private func selectedDestination() -> (id: String?, title: String?) {
    guard selectedRow > 0, recentNotes.indices.contains(selectedRow - 1) else {
      let title = newNoteTitleField.text?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return (nil, title.map { String($0.prefix(80)) }.flatMap { $0.isEmpty ? nil : $0 })
    }
    let note = recentNotes[selectedRow - 1]
    return (note.id, note.title)
  }

  private func updateNewNoteTitleAvailability() {
    let enabled = selectedRow == 0 && activeBatch == nil
    newNoteTitleField.isEnabled = enabled
    newNoteTitleContainer.alpha = enabled ? 1 : 0.5
  }

  private func loadAndStage(
    provider: NSItemProvider,
    index: Int,
    batch: BatchState,
    destination: (id: String?, title: String?),
    store: PrintNoteSharedStore,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    guard !batch.isCancelled else {
      completion(.failure(ShareError.cancelled))
      return
    }
    guard let resolved = resolveType(for: provider) else {
      completion(.failure(ShareError.unsupportedType))
      return
    }

    if [.image, .pdf, .file].contains(resolved.kind) {
      provider.loadFileRepresentation(forTypeIdentifier: resolved.identifier) {
        [weak self] url, error in
        guard let self else {
          completion(.failure(ShareError.couldNotLoad))
          return
        }
        if let url {
          completion(self.stage(
            fileURL: url,
            provider: provider,
            resolved: resolved,
            index: index,
            batch: batch,
            destination: destination,
            store: store
          ))
          return
        }
        self.loadGenericItem(
          provider: provider,
          resolved: resolved,
          index: index,
          batch: batch,
          destination: destination,
          store: store,
          priorError: error,
          completion: completion
        )
      }
      return
    }

    loadGenericItem(
      provider: provider,
      resolved: resolved,
      index: index,
      batch: batch,
      destination: destination,
      store: store,
      priorError: nil,
      completion: completion
    )
  }

  private func loadGenericItem(
    provider: NSItemProvider,
    resolved: ResolvedType,
    index: Int,
    batch: BatchState,
    destination: (id: String?, title: String?),
    store: PrintNoteSharedStore,
    priorError: Error?,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    provider.loadItem(forTypeIdentifier: resolved.identifier, options: nil) {
      [weak self] item, error in
      guard let self else {
        completion(.failure(ShareError.couldNotLoad))
        return
      }
      guard !batch.isCancelled else {
        completion(.failure(ShareError.cancelled))
        return
      }
      guard let item else {
        completion(.failure(error ?? priorError ?? ShareError.couldNotLoad))
        return
      }

      let result: Result<Void, Error>
      if let url = item as? URL {
        result = self.stage(
          loadedURL: url,
          provider: provider,
          resolved: resolved,
          index: index,
          batch: batch,
          destination: destination,
          store: store
        )
      } else if let url = item as? NSURL {
        result = self.stage(
          loadedURL: url as URL,
          provider: provider,
          resolved: resolved,
          index: index,
          batch: batch,
          destination: destination,
          store: store
        )
      } else if let text = item as? String {
        result = self.stage(
          text: text,
          provider: provider,
          resolved: resolved,
          index: index,
          batch: batch,
          destination: destination,
          store: store
        )
      } else if let data = item as? Data {
        result = self.stage(
          data: data,
          provider: provider,
          resolved: resolved,
          index: index,
          batch: batch,
          destination: destination,
          store: store
        )
      } else if let image = item as? UIImage, let data = image.pngData() {
        result = self.stage(
          data: data,
          provider: provider,
          resolved: ResolvedType(identifier: "public.png", kind: .image),
          index: index,
          batch: batch,
          destination: destination,
          store: store
        )
      } else {
        result = .failure(ShareError.unsupportedType)
      }
      completion(result)
    }
  }

  private func stage(
    loadedURL: URL,
    provider: NSItemProvider,
    resolved: ResolvedType,
    index: Int,
    batch: BatchState,
    destination: (id: String?, title: String?),
    store: PrintNoteSharedStore
  ) -> Result<Void, Error> {
    if loadedURL.isFileURL {
      return stage(
        fileURL: loadedURL,
        provider: provider,
        resolved: resolved,
        index: index,
        batch: batch,
        destination: destination,
        store: store
      )
    }
    do {
      _ = try store.stageURL(
        loadedURL,
        batchId: batch.id,
        inputIndex: index,
        name: provider.suggestedName,
        destinationDocumentId: destination.id,
        destinationTitle: destination.title
      )
      return finishStaging(batch: batch, store: store)
    } catch {
      return .failure(error)
    }
  }

  private func stage(
    fileURL: URL,
    provider: NSItemProvider,
    resolved: ResolvedType,
    index: Int,
    batch: BatchState,
    destination: (id: String?, title: String?),
    store: PrintNoteSharedStore
  ) -> Result<Void, Error> {
    do {
      let effectiveIdentifier = identifierForFile(
        fileURL,
        fallback: resolved.identifier
      )
      let type = sharedItemType(
        identifier: effectiveIdentifier,
        fallbackKind: resolved.kind
      )
      guard isSupportedFileItemType(type) else {
        return .failure(ShareError.unsupportedType)
      }
      _ = try store.stageFile(
        at: fileURL,
        batchId: batch.id,
        inputIndex: index,
        type: type,
        name: provider.suggestedName ?? fileURL.lastPathComponent,
        mimeType: preferredMIMEType(for: effectiveIdentifier),
        destinationDocumentId: destination.id,
        destinationTitle: destination.title
      )
      return finishStaging(batch: batch, store: store)
    } catch {
      return .failure(error)
    }
  }

  private func stage(
    text: String,
    provider: NSItemProvider,
    resolved: ResolvedType,
    index: Int,
    batch: BatchState,
    destination: (id: String?, title: String?),
    store: PrintNoteSharedStore
  ) -> Result<Void, Error> {
    if resolved.kind == .url, let url = URL(string: text), !url.isFileURL {
      return stage(
        loadedURL: url,
        provider: provider,
        resolved: resolved,
        index: index,
        batch: batch,
        destination: destination,
        store: store
      )
    }
    guard let data = text.data(using: .utf8) else {
      return .failure(ShareError.couldNotLoad)
    }
    do {
      _ = try store.stageData(
        data,
        batchId: batch.id,
        inputIndex: index,
        type: .text,
        name: suggestedName(provider: provider, identifier: "public.plain-text", fallback: "共有テキスト.txt"),
        mimeType: "text/plain",
        destinationDocumentId: destination.id,
        destinationTitle: destination.title
      )
      return finishStaging(batch: batch, store: store)
    } catch {
      return .failure(error)
    }
  }

  private func stage(
    data: Data,
    provider: NSItemProvider,
    resolved: ResolvedType,
    index: Int,
    batch: BatchState,
    destination: (id: String?, title: String?),
    store: PrintNoteSharedStore
  ) -> Result<Void, Error> {
    if resolved.kind == .url,
       let value = String(data: data, encoding: .utf8),
       let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) {
      return stage(
        loadedURL: url,
        provider: provider,
        resolved: resolved,
        index: index,
        batch: batch,
        destination: destination,
        store: store
      )
    }
    do {
      let effectiveIdentifier = identifierForSuggestedName(
        provider.suggestedName,
        fallback: resolved.identifier
      )
      let type = sharedItemType(
        identifier: effectiveIdentifier,
        fallbackKind: resolved.kind
      )
      guard isSupportedFileItemType(type) else {
        return .failure(ShareError.unsupportedType)
      }
      _ = try store.stageData(
        data,
        batchId: batch.id,
        inputIndex: index,
        type: type,
        name: suggestedName(
          provider: provider,
          identifier: effectiveIdentifier,
          fallback: defaultFileName(for: resolved.kind)
        ),
        mimeType: preferredMIMEType(for: effectiveIdentifier),
        destinationDocumentId: destination.id,
        destinationTitle: destination.title
      )
      return finishStaging(batch: batch, store: store)
    } catch {
      return .failure(error)
    }
  }

  private func finishStaging(
    batch: BatchState,
    store: PrintNoteSharedStore
  ) -> Result<Void, Error> {
    guard batch.isCancelled else { return .success(()) }
    try? store.cleanup(batchId: batch.id)
    return .failure(ShareError.cancelled)
  }

  private func resolveType(for provider: NSItemProvider) -> ResolvedType? {
    let identifiers = provider.registeredTypeIdentifiers
    let priorities: [(String, ResolvedType.Kind)] = [
      ("com.adobe.pdf", .pdf),
      ("public.image", .image),
      ("public.file-url", .fileURL),
      ("public.url", .url),
      ("public.text", .text),
      ("public.data", .file),
      ("public.content", .file),
      ("public.item", .file),
    ]
    for (target, kind) in priorities {
      if let identifier = identifiers.first(where: { conforms($0, to: target) }) {
        return ResolvedType(identifier: identifier, kind: kind)
      }
    }
    return nil
  }

  private func sharedItemType(
    identifier: String,
    fallbackKind: ResolvedType.Kind
  ) -> PrintNoteSharedItemType {
    if conforms(identifier, to: "com.adobe.pdf") { return .pdf }
    if conforms(identifier, to: "public.image") { return .image }
    if conforms(identifier, to: "public.text") { return .text }
    switch fallbackKind {
    case .image: return .image
    case .pdf: return .pdf
    case .text: return .text
    case .fileURL: return .file
    case .url: return .url
    case .file: return .file
    }
  }

  private func identifierForFile(_ url: URL, fallback: String) -> String {
    identifierForFilenameExtension(url.pathExtension, fallback: fallback)
  }

  private func identifierForSuggestedName(
    _ suggestedName: String?,
    fallback: String
  ) -> String {
    let fileExtension = suggestedName.map {
      URL(fileURLWithPath: $0).pathExtension
    } ?? ""
    return identifierForFilenameExtension(fileExtension, fallback: fallback)
  }

  private func identifierForFilenameExtension(
    _ fileExtension: String,
    fallback: String
  ) -> String {
    guard !fileExtension.isEmpty else { return fallback }
    if #available(iOS 14.0, *),
       let identifier = UTType(filenameExtension: fileExtension)?.identifier {
      return identifier
    }
    return UTTypeCreatePreferredIdentifierForTag(
      kUTTagClassFilenameExtension,
      fileExtension as CFString,
      nil
    )?.takeRetainedValue() as String? ?? fallback
  }

  private func isSupportedFileItemType(_ type: PrintNoteSharedItemType) -> Bool {
    switch type {
    case .image, .pdf, .text:
      return true
    case .url, .file:
      return false
    }
  }

  private func conforms(_ identifier: String, to target: String) -> Bool {
    if #available(iOS 14.0, *),
       let type = UTType(identifier),
       let targetType = UTType(target) {
      return type.conforms(to: targetType)
    }
    return UTTypeConformsTo(identifier as CFString, target as CFString)
  }

  private func preferredMIMEType(for identifier: String) -> String? {
    if #available(iOS 14.0, *) {
      return UTType(identifier)?.preferredMIMEType
    }
    return UTTypeCopyPreferredTagWithClass(
      identifier as CFString,
      kUTTagClassMIMEType
    )?.takeRetainedValue() as String?
  }

  private func preferredFilenameExtension(for identifier: String) -> String? {
    if #available(iOS 14.0, *) {
      return UTType(identifier)?.preferredFilenameExtension
    }
    return UTTypeCopyPreferredTagWithClass(
      identifier as CFString,
      kUTTagClassFilenameExtension
    )?.takeRetainedValue() as String?
  }

  private func suggestedName(
    provider: NSItemProvider,
    identifier: String,
    fallback: String
  ) -> String {
    var name = provider.suggestedName?.trimmingCharacters(
      in: .whitespacesAndNewlines
    ) ?? ""
    if name.isEmpty { name = fallback }
    if URL(fileURLWithPath: name).pathExtension.isEmpty,
       let fileExtension = preferredFilenameExtension(for: identifier) {
      name += ".\(fileExtension)"
    }
    return name
  }

  private func defaultFileName(for kind: ResolvedType.Kind) -> String {
    switch kind {
    case .image: return "共有画像"
    case .pdf: return "共有PDF.pdf"
    case .text: return "共有テキスト.txt"
    case .fileURL: return "共有ファイル"
    case .url: return "共有URL.txt"
    case .file: return "共有ファイル"
    }
  }

  private func presentError(_ error: Error) {
    guard presentedViewController == nil else { return }
    let alert = UIAlertController(
      title: "追加できませんでした",
      message: error.localizedDescription,
      preferredStyle: .alert
    )
    alert.addAction(UIAlertAction(title: "OK", style: .default))
    present(alert, animated: true)
  }
}

extension ShareViewController: UITableViewDataSource, UITableViewDelegate {
  func numberOfSections(in tableView: UITableView) -> Int { 1 }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    1 + recentNotes.count
  }

  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    "追加先"
  }

  func tableView(
    _ tableView: UITableView,
    cellForRowAt indexPath: IndexPath
  ) -> UITableViewCell {
    let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
    cell.accessoryType = indexPath.row == selectedRow ? .checkmark : .none
    cell.tintColor = .systemOrange
    cell.textLabel?.font = .preferredFont(forTextStyle: .body)
    cell.detailTextLabel?.font = .preferredFont(forTextStyle: .footnote)
    cell.detailTextLabel?.textColor = .secondaryLabel
    cell.imageView?.tintColor = .systemOrange

    if indexPath.row == 0 {
      cell.textLabel?.text = "新しいノート"
      cell.detailTextLabel?.text = "共有した内容からノートを作成"
      cell.imageView?.image = UIImage(systemName: "square.and.pencil")
    } else {
      let note = recentNotes[indexPath.row - 1]
      cell.textLabel?.text = note.title
      cell.detailTextLabel?.text = note.subject.isEmpty ? "最近のノート" : note.subject
      cell.imageView?.image = UIImage(systemName: "note.text")
    }
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    let previous = selectedRow
    selectedRow = indexPath.row
    updateNewNoteTitleAvailability()
    var paths = [indexPath]
    if previous != indexPath.row {
      paths.append(IndexPath(row: previous, section: 0))
    }
    tableView.reloadRows(at: paths, with: .none)
  }
}
