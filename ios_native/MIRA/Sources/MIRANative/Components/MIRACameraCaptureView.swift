import SwiftUI
import UIKit
import AVFoundation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import Combine

enum MIRAStoryCameraEditTool {
  case text
  case filters
  case adjust
}

enum MIRAStoryCameraCaptureMode: Equatable {
  case photoOnly
  case videoOnly

  case photoAndVideo
  var usesVideoCapture: Bool {
    self != .photoOnly
  }
}

struct MIRAStoryLiveCameraView: UIViewControllerRepresentable {
  var editedMedia: MIRAPickedMedia?
  var captureMode: MIRAStoryCameraCaptureMode = .photoOnly
  var showsMusicButton = true
  var showsGridOverlay = true
  var dismissesOnCapture = true
  var dismissesOnCancel = true
  var maximumVideoSeconds = CaptroPostVideoLimits.maxDurationSeconds
  var simpleCaptureUI = false
  var allowsMultiplePhotoCapture = false
  var maximumPhotoCount = 10
  var showsEditButton = true
  let onCapture: (MIRAPickedMedia) -> Void
  let onCancel: () -> Void
  let onMusic: () -> Void
  let onGallerySelection: ([MIRAPickedMedia]) -> Void
  let onEdit: (MIRAPickedMedia, MIRAStoryCameraEditTool) -> Void
  let onReviewStateChange: (Bool) -> Void

  @Environment(\.dismiss) private var dismiss

  init(
    editedMedia: MIRAPickedMedia? = nil,
    captureMode: MIRAStoryCameraCaptureMode = .photoOnly,
    showsMusicButton: Bool = true,
    showsGridOverlay: Bool = true,
    dismissesOnCapture: Bool = true,
    dismissesOnCancel: Bool = true,
    simpleCaptureUI: Bool = false,
    allowsMultiplePhotoCapture: Bool = false,
    maximumPhotoCount: Int = 10,
    maximumVideoSeconds: Double = CaptroPostVideoLimits.maxDurationSeconds,
    showsEditButton: Bool = true,
    onCapture: @escaping (MIRAPickedMedia) -> Void,
    onCancel: @escaping () -> Void = {},
    onMusic: @escaping () -> Void = {},
    onGallerySelection: @escaping ([MIRAPickedMedia]) -> Void = { _ in },
    onEdit: @escaping (MIRAPickedMedia, MIRAStoryCameraEditTool) -> Void = { _, _ in },
    onReviewStateChange: @escaping (Bool) -> Void = { _ in }
  ) {
    self.editedMedia = editedMedia
    self.captureMode = captureMode
    self.showsMusicButton = showsMusicButton
    self.showsGridOverlay = showsGridOverlay
    self.dismissesOnCapture = dismissesOnCapture
    self.dismissesOnCancel = dismissesOnCancel
    self.maximumVideoSeconds = maximumVideoSeconds
    self.simpleCaptureUI = simpleCaptureUI
    self.allowsMultiplePhotoCapture = allowsMultiplePhotoCapture
    self.maximumPhotoCount = maximumPhotoCount
    self.showsEditButton = showsEditButton
    self.onCapture = onCapture
    self.onCancel = onCancel
    self.onMusic = onMusic
    self.onGallerySelection = onGallerySelection
    self.onEdit = onEdit
    self.onReviewStateChange = onReviewStateChange
  }

  func makeUIViewController(context: Context) -> MIRAStoryCameraViewController {
    let controller = MIRAStoryCameraViewController()
    controller.captureMode = captureMode
    controller.showsMusicButton = showsMusicButton
    controller.showsGridOverlay = showsGridOverlay
    controller.maximumVideoSeconds = maximumVideoSeconds
    controller.simpleCaptureUI = simpleCaptureUI
    controller.allowsMultiplePhotoCapture = allowsMultiplePhotoCapture
    controller.maximumPhotoCount = maximumPhotoCount
    controller.showsEditButton = showsEditButton
    controller.delegate = context.coordinator
    return controller
  }

  func updateUIViewController(_ uiViewController: MIRAStoryCameraViewController, context: Context) {
    uiViewController.showsMusicButton = showsMusicButton
    uiViewController.showsGridOverlay = showsGridOverlay
    uiViewController.showsEditButton = showsEditButton
    if let editedMedia {
      uiViewController.applyEditedMedia(editedMedia)
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(
      onCapture: onCapture,
      onCancel: onCancel,
      onMusic: onMusic,
      onGallerySelection: onGallerySelection,
      onEdit: onEdit,
      onReviewStateChange: onReviewStateChange,
      dismissesOnCapture: dismissesOnCapture,
      dismissesOnCancel: dismissesOnCancel,
      dismiss: dismiss
    )
  }

  final class Coordinator: NSObject, MIRAStoryCameraViewControllerDelegate {
    private let onCapture: (MIRAPickedMedia) -> Void
    private let onCancel: () -> Void
    private let onMusic: () -> Void
    private let onGallerySelection: ([MIRAPickedMedia]) -> Void
    private let onEdit: (MIRAPickedMedia, MIRAStoryCameraEditTool) -> Void
    private let onReviewStateChange: (Bool) -> Void
    private let dismissesOnCapture: Bool
    private let dismissesOnCancel: Bool
    private let dismiss: DismissAction

    init(
      onCapture: @escaping (MIRAPickedMedia) -> Void,
      onCancel: @escaping () -> Void,
      onMusic: @escaping () -> Void,
      onGallerySelection: @escaping ([MIRAPickedMedia]) -> Void,
      onEdit: @escaping (MIRAPickedMedia, MIRAStoryCameraEditTool) -> Void,
      onReviewStateChange: @escaping (Bool) -> Void,
      dismissesOnCapture: Bool,
      dismissesOnCancel: Bool,
      dismiss: DismissAction
    ) {
      self.onCapture = onCapture
      self.onCancel = onCancel
      self.onMusic = onMusic
      self.onGallerySelection = onGallerySelection
      self.onEdit = onEdit
      self.onReviewStateChange = onReviewStateChange
      self.dismissesOnCapture = dismissesOnCapture
      self.dismissesOnCancel = dismissesOnCancel
      self.dismiss = dismiss
    }

    func storyCameraDidCancel() {
      onCancel()
      if dismissesOnCancel {
        dismiss()
      }
    }

    func storyCameraDidCapture(_ media: MIRAPickedMedia) {
      onCapture(media)
      if dismissesOnCapture {
        dismiss()
      }
    }

    func storyCameraDidRequestMusic() {
      onMusic()
    }

    func storyCameraDidPickGalleryMedia(_ mediaItems: [MIRAPickedMedia]) {
      onGallerySelection(mediaItems)
    }

    func storyCameraDidRequestEdit(_ media: MIRAPickedMedia, tool: MIRAStoryCameraEditTool) {
      onEdit(media, tool)
    }

    func storyCameraReviewStateDidChange(_ isReviewing: Bool) {
      onReviewStateChange(isReviewing)
    }
  }
}

protocol MIRAStoryCameraViewControllerDelegate: AnyObject {
  func storyCameraDidCancel()
  func storyCameraDidCapture(_ media: MIRAPickedMedia)
  func storyCameraDidRequestMusic()
  func storyCameraDidPickGalleryMedia(_ mediaItems: [MIRAPickedMedia])
  func storyCameraDidRequestEdit(_ media: MIRAPickedMedia, tool: MIRAStoryCameraEditTool)
  func storyCameraReviewStateDidChange(_ isReviewing: Bool)
}

/// Delivery outlives a view transition only while the user still owns this edit.
/// Temporary editor/permission presentation does not close it; Cancel and a
/// successful handoff do. This also rejects an export finishing after Cancel.
struct CaptroCameraDeliveryGate {
  private enum State { case editing, exporting, closed }
  private var state: State = .editing
  var acceptsResult: Bool { state == .editing }

  mutating func cancel() -> Bool {
    guard state != .closed else { return false }
    state = .closed
    return true
  }

  mutating func handOff() -> Bool {
    guard state == .editing else { return false }
    state = .closed
    return true
  }

  mutating func beginExport() -> Bool {
    guard state == .editing else { return false }
    state = .exporting
    return true
  }

  mutating func finishExport() -> Bool {
    guard state == .exporting else { return false }
    state = .closed
    return true
  }

  mutating func retryExport() -> Bool {
    guard state == .exporting else { return false }
    state = .editing
    return true
  }
}

final class MIRAStoryCameraViewController: UIViewController, PHPickerViewControllerDelegate {
  weak var delegate: MIRAStoryCameraViewControllerDelegate?
  var captureMode: MIRAStoryCameraCaptureMode = .photoOnly
  var showsMusicButton = true {
    didSet { updateMusicButtonVisibility() }
  }
  var showsGridOverlay = true {
    didSet { updateGridOverlayVisibility() }
  }
  var maximumVideoSeconds = CaptroPostVideoLimits.maxDurationSeconds
  var simpleCaptureUI = false
  var allowsMultiplePhotoCapture = false
  var maximumPhotoCount = 10
  private var capturedPhotos: [MIRAPickedMedia] = []
  var showsEditButton = true {
    didSet { if isViewLoaded { editRailButton.isHidden = simpleCaptureUI || !showsEditButton } }
  }

  private enum CameraMode: String, CaseIterable {
    case photo = "Photo"
    case video = "Video"
  }

  private enum TimerSetting: CaseIterable {
    case off
    case three
    case ten

    var seconds: Int {
      switch self {
      case .off: return 0
      case .three: return 3
      case .ten: return 10
      }
    }

    var title: String {
      seconds == 0 ? "Timer off" : "\(seconds)s"
    }
  }

  private enum FlashSetting: CaseIterable {
    case off
    case on
    case automatic

    var systemImage: String {
      switch self {
      case .off: return "bolt.slash.fill"
      case .on: return "bolt.fill"
      case .automatic: return "bolt.circle.fill"
      }
    }

    var photoMode: AVCaptureDevice.FlashMode {
      switch self {
      case .off: return .off
      case .on: return .on
      case .automatic: return .auto
      }
    }
  }

  private lazy var captureService = CaptroCameraCaptureService(maximumVideoSeconds: maximumVideoSeconds)
  private var deliveryGate = CaptroCameraDeliveryGate()
  private var captureSubscriptions = Set<AnyCancellable>()
  private let previewLayer = AVCaptureVideoPreviewLayer()
  private let imageManager = PHCachingImageManager()

  private var selectedMode: CameraMode = .photo
  private var timerSetting: TimerSetting = .off
  private var flashSetting: FlashSetting = .off
  private var countdownTimer: Timer?
  private var countdownValue = 0
  private var rawCaptureSupported = false
  private var rawCaptureEnabled = false
  private var initialZoomFactor: CGFloat = 1
  private var capturedMedia: MIRAPickedMedia?
  private var reviewVideoPlayer: AVPlayer?
  private var reviewVideoLayer: AVPlayerLayer?
  private var reviewVideoURL: URL?
  private var reviewVideoEndObserver: NSObjectProtocol?

  private let previewContainer = UIView()
  private let captureFlashView = UIView()
  private let gridOverlay = MIRACameraGridOverlayView()
  private let capturedImageView = UIImageView()
  private let textOverlayContainer = UIView()
  private let capturedPlayIcon = UIImageView(image: UIImage(systemName: "play.fill"))
  private let focusRing = UIView()
  private let loadingIndicator = UIActivityIndicatorView(style: .large)

  private let closeButton = UIButton(type: .system)
  private let flipButton = UIButton(type: .system)
  private let flashButton = UIButton(type: .system)
  private let rawButton = UIButton(type: .system)
  private let timerButton = UIButton(type: .system)
  private let gridButton = UIButton(type: .system)
  private let galleryRailButton = UIButton(type: .system)
  private let filtersButton = UIButton(type: .system)
  private let editRailButton = UIButton(type: .system)
  private let galleryButton = UIButton(type: .system)
  private let effectsButton = UIButton(type: .system)
  private let shutterButton = UIButton(type: .system)
  private let shutterFill = UIView()
  private let nextButton = UIButton(type: .system)
  private let modeStack = UIStackView()
  private let rightRail = UIStackView()
  private let inlineEditPanel = UIView()
  private let filterScrollView = UIScrollView()
  private let filterStack = UIStackView()
  private let adjustmentStack = UIStackView()
  private let brightnessSlider = UISlider()
  private let contrastSlider = UISlider()
  private let saturationSlider = UISlider()
  private let reviewToolsStack = UIStackView()
  private let reviewBar = UIStackView()
  private var modeButtons: [CameraMode: UIButton] = [:]
  private var lastAppliedEditedMediaSignature: String?
  private var inlineEditPanelHeightConstraint: NSLayoutConstraint?
  private var inlinePanelConstraints: [NSLayoutConstraint] = []
  private var capturedOriginalImage: UIImage?
  private var activeFilter: MIRANativeEditorFilter = .original
  private var activeBrightness: Double = 0
  private var activeContrast: Double = 1
  private var activeSaturation: Double = 1
  private var textLabels: [UILabel] = []

  private let messageLabel: UILabel = {
    let label = UILabel()
    label.textColor = .white
    label.textAlignment = .center
    label.numberOfLines = 0
    label.font = .systemFont(ofSize: 15, weight: .semibold)
    label.backgroundColor = UIColor.black.withAlphaComponent(0.32)
    label.layer.cornerRadius = 16
    label.clipsToBounds = true
    label.isHidden = true
    return label
  }()

  private let countdownLabel: UILabel = {
    let label = UILabel()
    label.textColor = .white
    label.textAlignment = .center
    label.font = .systemFont(ofSize: 86, weight: .bold)
    label.layer.shadowColor = UIColor.black.cgColor
    label.layer.shadowOpacity = 0.24
    label.layer.shadowRadius = 18
    label.layer.shadowOffset = CGSize(width: 0, height: 8)
    label.isHidden = true
    return label
  }()

  override func viewDidLoad() {
    super.viewDidLoad()
    selectedMode = captureMode == .videoOnly ? .video : .photo
    view.backgroundColor = UIColor(red: 0.025, green: 0.029, blue: 0.032, alpha: 1)
    installPreview()
    installControls()
    installGestures()
    updateModeSelection()
    updateTimerButton()
    updateFlashButton()
    setReviewMode(false)
    prepareCamera()
    if !simpleCaptureUI { loadRecentGalleryThumbnailIfAllowed() }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    previewLayer.frame = previewContainer.bounds
    reviewVideoLayer?.frame = capturedImageView.bounds
    if let orientation = view.window?.windowScene?.interfaceOrientation {
      captureService.setOrientation(orientation)
      if let connection = previewLayer.connection, connection.isVideoOrientationSupported {
        connection.videoOrientation = captureService.previewOrientation
      }
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if capturedMedia == nil && deliveryGate.acceptsResult { captureService.resume() }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    countdownTimer?.invalidate()
    captureService.suspend()
    cleanupReviewVideoPlayer()
  }

  private func installPreview() {
    previewContainer.translatesAutoresizingMaskIntoConstraints = false
    previewContainer.backgroundColor = .black
    previewContainer.clipsToBounds = true
    previewContainer.layer.cornerRadius = simpleCaptureUI ? 0 : 34
    previewContainer.layer.cornerCurve = .continuous
    previewContainer.layer.shadowColor = UIColor.black.cgColor
    previewContainer.layer.shadowOpacity = simpleCaptureUI ? 0 : 0.26
    previewContainer.layer.shadowRadius = 34
    previewContainer.layer.shadowOffset = CGSize(width: 0, height: 16)

    previewLayer.videoGravity = .resizeAspectFill
    previewLayer.backgroundColor = UIColor.black.cgColor
    previewContainer.layer.addSublayer(previewLayer)

    gridOverlay.translatesAutoresizingMaskIntoConstraints = false
    gridOverlay.isHidden = !showsGridOverlay
    previewContainer.addSubview(gridOverlay)

    capturedImageView.translatesAutoresizingMaskIntoConstraints = false
    capturedImageView.contentMode = .scaleAspectFit
    capturedImageView.clipsToBounds = true
    capturedImageView.isHidden = true
    previewContainer.addSubview(capturedImageView)

    captureFlashView.translatesAutoresizingMaskIntoConstraints = false
    captureFlashView.backgroundColor = UIColor.white.withAlphaComponent(0.18)
    captureFlashView.alpha = 0
    captureFlashView.isUserInteractionEnabled = false
    previewContainer.addSubview(captureFlashView)

    textOverlayContainer.translatesAutoresizingMaskIntoConstraints = false
    textOverlayContainer.backgroundColor = .clear
    textOverlayContainer.clipsToBounds = true
    textOverlayContainer.isHidden = true
    previewContainer.addSubview(textOverlayContainer)

    capturedPlayIcon.translatesAutoresizingMaskIntoConstraints = false
    capturedPlayIcon.tintColor = .white
    capturedPlayIcon.contentMode = .scaleAspectFit
    capturedPlayIcon.isHidden = true
    previewContainer.addSubview(capturedPlayIcon)

    focusRing.frame = CGRect(x: 0, y: 0, width: 82, height: 82)
    focusRing.layer.borderColor = UIColor.white.withAlphaComponent(0.92).cgColor
    focusRing.layer.borderWidth = 1.6
    focusRing.layer.cornerRadius = 41
    focusRing.alpha = 0
    previewContainer.addSubview(focusRing)

    loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
    loadingIndicator.color = .white
    loadingIndicator.startAnimating()
    previewContainer.addSubview(loadingIndicator)

    view.addSubview(previewContainer)

    NSLayoutConstraint.activate([
      gridOverlay.topAnchor.constraint(equalTo: previewContainer.topAnchor),
      gridOverlay.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
      gridOverlay.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
      gridOverlay.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),

      capturedImageView.topAnchor.constraint(equalTo: previewContainer.topAnchor),
      capturedImageView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
      capturedImageView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
      capturedImageView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),

      captureFlashView.topAnchor.constraint(equalTo: previewContainer.topAnchor),
      captureFlashView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
      captureFlashView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
      captureFlashView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),

      textOverlayContainer.topAnchor.constraint(equalTo: previewContainer.topAnchor),
      textOverlayContainer.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
      textOverlayContainer.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
      textOverlayContainer.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),

      capturedPlayIcon.centerXAnchor.constraint(equalTo: previewContainer.centerXAnchor),
      capturedPlayIcon.centerYAnchor.constraint(equalTo: previewContainer.centerYAnchor),
      capturedPlayIcon.widthAnchor.constraint(equalToConstant: 76),
      capturedPlayIcon.heightAnchor.constraint(equalToConstant: 76),

      loadingIndicator.centerXAnchor.constraint(equalTo: previewContainer.centerXAnchor),
      loadingIndicator.centerYAnchor.constraint(equalTo: previewContainer.centerYAnchor)
    ])
  }

  private func installControls() {
    configureCircleButton(closeButton, systemImage: "xmark", action: #selector(cancelTapped))
    configureCircleButton(flipButton, systemImage: "arrow.triangle.2.circlepath.camera", action: #selector(flipCamera))
    configureCircleButton(flashButton, systemImage: flashSetting.systemImage, action: #selector(cycleFlash))
    configureCircleButton(rawButton, systemImage: "camera.aperture", action: #selector(toggleRawCapture))
    rawButton.setTitle("RAW", for: .normal)
    rawButton.setImage(nil, for: .normal)
    rawButton.titleLabel?.font = .systemFont(ofSize: 11, weight: .heavy)
    rawButton.isHidden = true
    configureCircleButton(gridButton, systemImage: "music.note", action: #selector(musicTapped))
    configureCircleButton(galleryRailButton, systemImage: "photo.on.rectangle", action: #selector(openGallery))
    configureCircleButton(filtersButton, systemImage: "wand.and.stars", action: #selector(filtersTapped))
    configureCircleButton(editRailButton, systemImage: "pencil", action: #selector(editRailTapped))
    configureCircleButton(effectsButton, systemImage: "sparkles", action: #selector(filtersTapped))
    effectsButton.isHidden = true
    configureCircleButton(galleryButton, systemImage: "photo", action: #selector(openGallery))
    configureNextButton()

    rightRail.axis = .vertical
    rightRail.spacing = 12
    rightRail.alignment = .center
    rightRail.translatesAutoresizingMaskIntoConstraints = false
    [flipButton, flashButton, rawButton, gridButton, editRailButton].forEach {
      rightRail.addArrangedSubview($0)
      $0.widthAnchor.constraint(equalToConstant: 48).isActive = true
      $0.heightAnchor.constraint(equalToConstant: 48).isActive = true
    }

    shutterButton.translatesAutoresizingMaskIntoConstraints = false
    shutterButton.backgroundColor = .clear
    shutterButton.layer.cornerRadius = 42
    shutterButton.layer.borderWidth = 4
    shutterButton.layer.borderColor = UIColor.white.cgColor
    shutterButton.layer.shadowColor = UIColor.black.cgColor
    shutterButton.layer.shadowOpacity = 0.22
    shutterButton.layer.shadowRadius = 18
    shutterButton.layer.shadowOffset = CGSize(width: 0, height: 10)
    shutterButton.addTarget(self, action: #selector(capturePressed), for: .touchUpInside)
    shutterButton.addTarget(self, action: #selector(captureTouchDown), for: .touchDown)
    shutterButton.addTarget(self, action: #selector(captureTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])

    shutterFill.translatesAutoresizingMaskIntoConstraints = false
    shutterFill.backgroundColor = UIColor.white.withAlphaComponent(0.82)
    shutterFill.layer.cornerRadius = 31
    shutterFill.isUserInteractionEnabled = false
    shutterButton.addSubview(shutterFill)

    modeStack.axis = .horizontal
    modeStack.alignment = .center
    modeStack.spacing = 8
    modeStack.translatesAutoresizingMaskIntoConstraints = false
    availableCameraModes.forEach { mode in
      let button = UIButton(type: .system)
      button.setTitle(mode.rawValue, for: .normal)
      button.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
      button.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
      button.layer.cornerRadius = 17
      button.layer.cornerCurve = .continuous
      button.addTarget(self, action: #selector(modeTapped(_:)), for: .touchUpInside)
      button.accessibilityLabel = "\(mode.rawValue) mode"
      modeButtons[mode] = button
      modeStack.addArrangedSubview(button)
    }

    reviewToolsStack.axis = .horizontal
    reviewToolsStack.spacing = 10
    reviewToolsStack.distribution = .fillEqually
    reviewToolsStack.translatesAutoresizingMaskIntoConstraints = false

    reviewBar.axis = .horizontal
    reviewBar.spacing = 12
    reviewBar.distribution = .fillEqually
    reviewBar.translatesAutoresizingMaskIntoConstraints = false

    inlineEditPanel.translatesAutoresizingMaskIntoConstraints = false
    inlineEditPanel.backgroundColor = UIColor.black.withAlphaComponent(0.58)
    inlineEditPanel.layer.cornerRadius = 24
    inlineEditPanel.layer.cornerCurve = .continuous
    inlineEditPanel.layer.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
    inlineEditPanel.layer.borderWidth = 1
    inlineEditPanel.clipsToBounds = true
    inlineEditPanel.isHidden = true

    filterScrollView.translatesAutoresizingMaskIntoConstraints = false
    filterScrollView.showsHorizontalScrollIndicator = false
    filterStack.axis = .horizontal
    filterStack.spacing = 10
    filterStack.alignment = .center
    filterStack.translatesAutoresizingMaskIntoConstraints = false
    filterScrollView.addSubview(filterStack)

    adjustmentStack.axis = .vertical
    adjustmentStack.spacing = 8
    adjustmentStack.translatesAutoresizingMaskIntoConstraints = false
    configureAdjustmentSlider(brightnessSlider, value: 0, minimum: -0.35, maximum: 0.35)
    configureAdjustmentSlider(contrastSlider, value: 1, minimum: 0.65, maximum: 1.45)
    configureAdjustmentSlider(saturationSlider, value: 1, minimum: 0, maximum: 1.8)
    [
      adjustmentRow(title: "Brightness", slider: brightnessSlider),
      adjustmentRow(title: "Contrast", slider: contrastSlider),
      adjustmentRow(title: "Saturation", slider: saturationSlider)
    ].forEach { adjustmentStack.addArrangedSubview($0) }

    messageLabel.translatesAutoresizingMaskIntoConstraints = false
    countdownLabel.translatesAutoresizingMaskIntoConstraints = false

    [closeButton, rightRail, shutterButton, nextButton, galleryButton, effectsButton, modeStack, inlineEditPanel, reviewToolsStack, reviewBar, messageLabel, countdownLabel].forEach {
      view.addSubview($0)
    }
    inlineEditPanelHeightConstraint = inlineEditPanel.heightAnchor.constraint(equalToConstant: 58)
    inlineEditPanelHeightConstraint?.isActive = true

    NSLayoutConstraint.activate([
      previewContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: simpleCaptureUI ? 0 : 6),
      previewContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: simpleCaptureUI ? 0 : 6),
      previewContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: simpleCaptureUI ? 0 : -6),
      previewContainer.bottomAnchor.constraint(equalTo: modeStack.topAnchor, constant: -18),

      closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 22),
      closeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
      closeButton.widthAnchor.constraint(equalToConstant: 54),
      closeButton.heightAnchor.constraint(equalToConstant: 54),

      rightRail.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
      rightRail.centerYAnchor.constraint(equalTo: previewContainer.centerYAnchor),

      modeStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      modeStack.bottomAnchor.constraint(equalTo: shutterButton.topAnchor, constant: -16),

      shutterButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      shutterButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
      shutterButton.widthAnchor.constraint(equalToConstant: 84),
      shutterButton.heightAnchor.constraint(equalToConstant: 84),

      shutterFill.centerXAnchor.constraint(equalTo: shutterButton.centerXAnchor),
      shutterFill.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
      shutterFill.widthAnchor.constraint(equalToConstant: 62),
      shutterFill.heightAnchor.constraint(equalToConstant: 62),

      nextButton.leadingAnchor.constraint(equalTo: shutterButton.trailingAnchor, constant: 18),
      nextButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
      nextButton.widthAnchor.constraint(equalToConstant: 86),
      nextButton.heightAnchor.constraint(equalToConstant: 52),

      galleryButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
      galleryButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
      galleryButton.widthAnchor.constraint(equalToConstant: 56),
      galleryButton.heightAnchor.constraint(equalToConstant: 56),

      effectsButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
      effectsButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
      effectsButton.widthAnchor.constraint(equalToConstant: 56),
      effectsButton.heightAnchor.constraint(equalToConstant: 56),

      reviewBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      reviewBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
      reviewBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
      reviewBar.heightAnchor.constraint(equalToConstant: 56),

      reviewToolsStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      reviewToolsStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
      reviewToolsStack.bottomAnchor.constraint(equalTo: reviewBar.topAnchor, constant: -12),
      reviewToolsStack.heightAnchor.constraint(equalToConstant: 46),

      inlineEditPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
      inlineEditPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
      inlineEditPanel.bottomAnchor.constraint(equalTo: reviewToolsStack.topAnchor, constant: -10),

      messageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 34),
      messageLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -34),
      messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),

      countdownLabel.centerXAnchor.constraint(equalTo: previewContainer.centerXAnchor),
      countdownLabel.centerYAnchor.constraint(equalTo: previewContainer.centerYAnchor)
    ])
  }

  private func installGestures() {
    let tap = UITapGestureRecognizer(target: self, action: #selector(focusAndExpose(_:)))
    previewContainer.addGestureRecognizer(tap)

    let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchToZoom(_:)))
    previewContainer.addGestureRecognizer(pinch)
  }

  private func configureCircleButton(_ button: UIButton, systemImage: String, action: Selector) {
    button.translatesAutoresizingMaskIntoConstraints = false
    button.tintColor = .white
    button.setImage(UIImage(systemName: systemImage), for: .normal)
    button.imageView?.contentMode = .scaleAspectFit
    button.backgroundColor = UIColor.black.withAlphaComponent(0.34)
    button.layer.cornerRadius = 26
    button.layer.cornerCurve = .continuous
    button.layer.borderWidth = 1
    button.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
    button.layer.shadowColor = UIColor.black.cgColor
    button.layer.shadowOpacity = 0.18
    button.layer.shadowRadius = 14
    button.layer.shadowOffset = CGSize(width: 0, height: 8)
    button.clipsToBounds = true
    button.addTarget(self, action: action, for: .touchUpInside)
    button.accessibilityTraits.insert(.button)
  }

  private func configureNextButton() {
    nextButton.translatesAutoresizingMaskIntoConstraints = false
    nextButton.setTitle(confirmButtonTitle, for: .normal)
    nextButton.setTitleColor(.white, for: .normal)
    nextButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
    nextButton.backgroundColor = UIColor(red: 0.09, green: 0.175, blue: 0.105, alpha: 1)
    nextButton.layer.cornerRadius = 26
    nextButton.layer.cornerCurve = .continuous
    nextButton.layer.shadowColor = UIColor.black.cgColor
    nextButton.layer.shadowOpacity = 0.16
    nextButton.layer.shadowRadius = 14
    nextButton.layer.shadowOffset = CGSize(width: 0, height: 8)
    nextButton.isHidden = true
    nextButton.accessibilityLabel = confirmButtonTitle
    nextButton.accessibilityTraits.insert(.button)
    nextButton.addTarget(self, action: #selector(confirmCapturedMedia), for: .touchUpInside)
  }

  private var confirmButtonTitle: String {
    "Next"
  }

  private func configureAdjustmentSlider(_ slider: UISlider, value: Float, minimum: Float, maximum: Float) {
    slider.minimumValue = minimum
    slider.maximumValue = maximum
    slider.value = value
    slider.minimumTrackTintColor = .white
    slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.22)
    slider.thumbTintColor = .white
    slider.addTarget(self, action: #selector(adjustmentSliderChanged), for: .valueChanged)
  }

  private func adjustmentRow(title: String, slider: UISlider) -> UIView {
    let row = UIStackView()
    row.axis = .horizontal
    row.spacing = 10
    row.alignment = .center
    let label = UILabel()
    label.text = title
    label.textColor = .white
    label.font = .systemFont(ofSize: 13, weight: .semibold)
    label.widthAnchor.constraint(equalToConstant: 82).isActive = true
    row.addArrangedSubview(label)
    row.addArrangedSubview(slider)
    return row
  }

  private func prepareCamera() {
    previewLayer.session = captureService.session
    captureService.$state.sink { [weak self] state in
      guard let self else { return }
      self.shutterButton.isEnabled = state == .ready || state == .recording
      self.flipButton.isEnabled = state == .ready
      self.modeStack.isUserInteractionEnabled = !state.isBusy
      if state == .starting { self.loadingIndicator.startAnimating() }
      else { self.loadingIndicator.stopAnimating() }
      self.setRecordingState(state == .recording)
      if state == .ready { self.messageLabel.isHidden = true; self.updateFlashAvailability() }
    }.store(in: &captureSubscriptions)
    captureService.$previewOrientation.sink { [weak self] orientation in
      guard let connection = self?.previewLayer.connection, connection.isVideoOrientationSupported else { return }
      connection.videoOrientation = orientation
    }.store(in: &captureSubscriptions)
    captureService.$isFrontCamera.sink { [weak self] front in
      guard let connection = self?.previewLayer.connection, connection.isVideoMirroringSupported else { return }
      connection.automaticallyAdjustsVideoMirroring = false
      connection.isVideoMirrored = front
    }.store(in: &captureSubscriptions)
    captureService.$result.compactMap { $0 }.sink { [weak self] media in
      self?.showCapturedMedia(media)
    }.store(in: &captureSubscriptions)
    captureService.$errorMessage.compactMap { $0 }.sink { [weak self] message in
      self?.messageLabel.text = message; self?.messageLabel.isHidden = false
    }.store(in: &captureSubscriptions)
    captureService.$notice.compactMap { $0 }.sink { [weak self] message in
      self?.showTransientMessage(message)
    }.store(in: &captureSubscriptions)
    NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        guard let self, self.viewIfLoaded?.window != nil, self.capturedMedia == nil,
              self.deliveryGate.acceptsResult else { return }
        self.captureService.resume()
      }.store(in: &captureSubscriptions)
    if captureMode == .videoOnly { captureService.setMode(.video) }
    captureService.start()
  }

  private func showCameraUnavailableMessage() {
    loadingIndicator.stopAnimating()
    messageLabel.text = "Camera access is needed to create. Turn it on in Settings, then try again."
    messageLabel.isHidden = false
  }

  private func showTransientMessage(_ text: String) {
    messageLabel.text = text
    messageLabel.alpha = 0
    messageLabel.isHidden = false
    UIView.animate(withDuration: 0.18) {
      self.messageLabel.alpha = 1
    } completion: { _ in
      UIView.animate(withDuration: 0.22, delay: 1.45, options: []) {
        self.messageLabel.alpha = 0
      } completion: { _ in
        self.messageLabel.isHidden = true
        self.messageLabel.alpha = 1
      }
    }
  }

  private func updateModeSelection() {
    modeButtons.forEach { mode, button in
      let isSelected = mode == selectedMode
      button.backgroundColor = isSelected ? .white : UIColor.black.withAlphaComponent(0.26)
      button.setTitleColor(isSelected ? .black : UIColor.white.withAlphaComponent(0.82), for: .normal)
    }
  }

  private var availableCameraModes: [CameraMode] {
    captureMode == .videoOnly ? [.video] : captureMode == .photoOnly ? [.photo] : [.photo, .video]
  }

  private func updateTimerButton() {
    let title = timerSetting == .off ? nil : "\(timerSetting.seconds)"
    timerButton.setTitle(title, for: .normal)
    timerButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
    timerButton.tintColor = .white
    timerButton.backgroundColor = timerSetting == .off ? UIColor.black.withAlphaComponent(0.30) : UIColor.white.withAlphaComponent(0.24)
    timerButton.accessibilityLabel = timerSetting.title
  }

  private func updateFlashButton() {
    flashButton.setImage(UIImage(systemName: flashSetting.systemImage), for: .normal)
    flashButton.accessibilityLabel = "Flash \(flashSetting)"
  }

  private func updateRawButton() {
    rawButton.isHidden = !rawCaptureSupported || capturedMedia != nil || selectedMode != .photo || captureMode == .videoOnly
    rawButton.backgroundColor = rawCaptureEnabled ? UIColor.white.withAlphaComponent(0.26) : UIColor.black.withAlphaComponent(0.34)
    rawButton.setTitleColor(rawCaptureEnabled ? .white : UIColor.white.withAlphaComponent(0.86), for: .normal)
    rawButton.accessibilityLabel = rawCaptureEnabled ? "RAW capture on" : "RAW capture off"
  }

  private func updateFlashAvailability() {
    let isAvailable = captureService.hasFlash || captureService.hasTorch
    flashButton.isEnabled = isAvailable
    flashButton.alpha = isAvailable ? 1 : 0.38
  }

  private func setReviewMode(_ isReviewing: Bool) {
    delegate?.storyCameraReviewStateDidChange(isReviewing)
    capturedImageView.isHidden = !isReviewing
    textOverlayContainer.isHidden = !isReviewing
    capturedPlayIcon.isHidden = !isReviewing || capturedMedia?.kind != .video
    reviewToolsStack.isHidden = true
    reviewBar.isHidden = true
    if !isReviewing {
      inlineEditPanel.isHidden = true
    }
    rightRail.isHidden = false
    flipButton.isHidden = false
    flashButton.isHidden = false
    rawButton.isHidden = isReviewing || !rawCaptureSupported || selectedMode != .photo || captureMode == .videoOnly
    updateMusicButtonVisibility()
    editRailButton.isHidden = simpleCaptureUI || !showsEditButton
    editRailButton.alpha = capturedMedia == nil ? 0.62 : 1
    shutterButton.isHidden = false
    shutterFill.isHidden = false
    shutterFill.backgroundColor = isReviewing ? UIColor.white.withAlphaComponent(0.34) : UIColor.white.withAlphaComponent(0.82)
    shutterButton.accessibilityLabel = isReviewing ? "Retake" : "Capture"
    nextButton.isHidden = !isReviewing && capturedPhotos.isEmpty
    modeStack.isHidden = availableCameraModes.count <= 1
    galleryButton.isHidden = simpleCaptureUI
    galleryRailButton.isHidden = simpleCaptureUI
    effectsButton.isHidden = true
  }

  private func setRecordingState(_ isRecording: Bool) {
    UIView.animate(withDuration: 0.16) {
      self.shutterFill.backgroundColor = isRecording ? UIColor.systemRed.withAlphaComponent(0.92) : UIColor.white.withAlphaComponent(0.82)
      self.shutterFill.transform = isRecording ? CGAffineTransform(scaleX: 0.72, y: 0.72) : .identity
      self.shutterFill.layer.cornerRadius = isRecording ? 12 : 31
    }
  }

  private func showFilterPanel() {
    guard capturedMedia?.kind == .image else {
      showTransientMessage("Video filters are coming soon.")
      return
    }
    clearInlinePanel()
    inlineEditPanelHeightConstraint?.constant = 58
    inlineEditPanel.addSubview(filterScrollView)
    inlinePanelConstraints = [
      filterScrollView.topAnchor.constraint(equalTo: inlineEditPanel.topAnchor),
      filterScrollView.leadingAnchor.constraint(equalTo: inlineEditPanel.leadingAnchor, constant: 10),
      filterScrollView.trailingAnchor.constraint(equalTo: inlineEditPanel.trailingAnchor, constant: -10),
      filterScrollView.bottomAnchor.constraint(equalTo: inlineEditPanel.bottomAnchor),
      filterStack.topAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.topAnchor),
      filterStack.leadingAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.leadingAnchor),
      filterStack.trailingAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.trailingAnchor),
      filterStack.bottomAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.bottomAnchor),
      filterStack.heightAnchor.constraint(equalTo: filterScrollView.frameLayoutGuide.heightAnchor)
    ]
    NSLayoutConstraint.activate(inlinePanelConstraints)
    MIRANativeEditorFilter.allCases.forEach { filter in
      let button = inlinePillButton(title: filter.title, isSelected: filter == activeFilter)
      button.addAction(UIAction { [weak self] _ in
        self?.activeFilter = filter
        self?.showFilterPanel()
        self?.applyCurrentPhotoPreview()
      }, for: .touchUpInside)
      filterStack.addArrangedSubview(button)
    }
    showInlinePanel()
  }

  private func showAdjustPanel() {
    guard capturedMedia?.kind == .image else {
      showTransientMessage("Video adjustments are coming soon.")
      return
    }
    clearInlinePanel()
    inlineEditPanelHeightConstraint?.constant = 132
    inlineEditPanel.addSubview(adjustmentStack)
    inlinePanelConstraints = [
      adjustmentStack.topAnchor.constraint(equalTo: inlineEditPanel.topAnchor, constant: 12),
      adjustmentStack.leadingAnchor.constraint(equalTo: inlineEditPanel.leadingAnchor, constant: 16),
      adjustmentStack.trailingAnchor.constraint(equalTo: inlineEditPanel.trailingAnchor, constant: -16),
      adjustmentStack.bottomAnchor.constraint(equalTo: inlineEditPanel.bottomAnchor, constant: -12)
    ]
    NSLayoutConstraint.activate(inlinePanelConstraints)
    showInlinePanel()
  }

  private func showInlinePanel() {
    inlineEditPanel.isHidden = false
    UIView.animate(withDuration: 0.16) {
      self.view.layoutIfNeeded()
    }
  }

  private func clearInlinePanel() {
    NSLayoutConstraint.deactivate(inlinePanelConstraints)
    inlinePanelConstraints = []
    inlineEditPanel.subviews.forEach { $0.removeFromSuperview() }
    filterStack.arrangedSubviews.forEach { view in
      filterStack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
  }

  private func inlinePillButton(title: String, isSelected: Bool) -> UIButton {
    let button = UIButton(type: .system)
    button.setTitle(title, for: .normal)
    button.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
    button.setTitleColor(isSelected ? .black : .white, for: .normal)
    button.backgroundColor = isSelected ? .white : UIColor.white.withAlphaComponent(0.16)
    button.layer.cornerRadius = 18
    button.layer.cornerCurve = .continuous
    button.contentEdgeInsets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
    return button
  }

  @objc private func cancelTapped() {
    guard deliveryGate.cancel() else { return }
    countdownTimer?.invalidate()
    captureService.suspend() // Finalize an in-flight recording without accepting its result.
    cleanupReviewVideoPlayer()
    delegate?.storyCameraDidCancel()
  }

  @objc private func modeTapped(_ sender: UIButton) {
    guard !captureService.state.isBusy else { return }
    guard let mode = modeButtons.first(where: { $0.value === sender })?.key else { return }
    selectedMode = mode
    captureService.setMode(mode == .video ? .video : .photo)
    CaptroHaptics.light()
    UIView.animate(withDuration: 0.18) {
      self.updateModeSelection()
      self.updateRawButton()
      self.modeStack.layoutIfNeeded()
    }
  }


  @objc private func cycleTimer() {
    let values = TimerSetting.allCases
    let nextIndex = (values.firstIndex(of: timerSetting) ?? 0) + 1
    timerSetting = values[nextIndex % values.count]
    updateTimerButton()
    CaptroHaptics.light()
  }

  @objc private func cycleFlash() {
    let values = FlashSetting.allCases
    let nextIndex = (values.firstIndex(of: flashSetting) ?? 0) + 1
    flashSetting = values[nextIndex % values.count]
    captureService.setFlash(flashSetting == .on ? .on : flashSetting == .automatic ? .auto : .off)
    updateFlashButton()
    CaptroHaptics.light()
  }

  @objc private func toggleRawCapture() {
    guard rawCaptureSupported else { return }
    rawCaptureEnabled.toggle()
    updateRawButton()
    CaptroHaptics.light()
    showTransientMessage(rawCaptureEnabled ? "RAW capture on. Posting still uses optimized feed media." : "RAW capture off.")
  }

  @objc private func toggleGrid() {
    guard showsGridOverlay else { return }
    gridOverlay.isHidden.toggle()
    gridButton.backgroundColor = gridOverlay.isHidden ? UIColor.black.withAlphaComponent(0.30) : UIColor.white.withAlphaComponent(0.24)
    CaptroHaptics.light()
  }

  @objc private func musicTapped() {
    guard showsMusicButton else { return }
    CaptroHaptics.light()
    delegate?.storyCameraDidRequestMusic()
  }

  private func updateMusicButtonVisibility() {
    gridButton.isHidden = !showsMusicButton
    gridButton.isEnabled = showsMusicButton
  }

  private func updateGridOverlayVisibility() {
    gridOverlay.isHidden = !showsGridOverlay
  }

  @objc private func filtersTapped() {
    guard capturedMedia != nil else {
      showTransientMessage("Filters are available after capture.")
      return
    }
    showFilterPanel()
  }

  @objc private func editRailTapped() {
    guard capturedMedia != nil else {
      showTransientMessage("Capture a photo or video first, then tap Edit.")
      return
    }
    editCapturedMedia()
  }

  @objc private func editTextTapped() {
    guard capturedMedia != nil else { return }
    CaptroHaptics.light()
    presentTextEditor()
  }

  @objc private func editFiltersTapped() {
    guard capturedMedia != nil else { return }
    CaptroHaptics.light()
    showFilterPanel()
  }

  @objc private func editAdjustTapped() {
    guard capturedMedia != nil else { return }
    CaptroHaptics.light()
    showAdjustPanel()
  }

  private func presentTextEditor(for label: UILabel? = nil) {
    let alert = UIAlertController(title: label == nil ? "Add text" : "Edit text", message: nil, preferredStyle: .alert)
    alert.addTextField { textField in
      textField.placeholder = "Text"
      textField.text = label?.text == "Text" ? "" : label?.text
      textField.autocapitalizationType = .sentences
    }
    alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
    if let label {
      alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self, weak label] _ in
        guard let self, let label else { return }
        self.textLabels.removeAll { $0 === label }
        label.removeFromSuperview()
      })
    }
    alert.addAction(UIAlertAction(title: label == nil ? "Add" : "Save", style: .default) { [weak self, weak label] _ in
      guard let self else { return }
      let text = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !text.isEmpty else { return }
      if let label {
        label.text = text
        label.sizeToFit()
        label.bounds = CGRect(
          x: 0,
          y: 0,
          width: min(max(label.bounds.width + 28, 96), self.textOverlayContainer.bounds.width - 36),
          height: label.bounds.height + 12
        )
      } else {
        self.addTextLabel(text)
      }
    })
    present(alert, animated: true)
  }

  private func addTextLabel(_ text: String) {
    let label = UILabel()
    label.text = text
    label.textColor = .white
    label.textAlignment = .center
    label.numberOfLines = 0
    label.font = .systemFont(ofSize: 34, weight: .semibold)
    label.layer.shadowColor = UIColor.black.cgColor
    label.layer.shadowOpacity = 0.36
    label.layer.shadowRadius = 10
    label.layer.shadowOffset = CGSize(width: 0, height: 4)
    label.isUserInteractionEnabled = true
    label.accessibilityLabel = "Text overlay"
    label.sizeToFit()
    let width = min(max(label.bounds.width + 34, 120), textOverlayContainer.bounds.width - 44)
    label.bounds = CGRect(x: 0, y: 0, width: width, height: max(label.bounds.height + 16, 52))
    label.center = CGPoint(x: textOverlayContainer.bounds.midX, y: textOverlayContainer.bounds.midY)
    label.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(textOverlayPanned(_:))))
    label.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(textOverlayPinched(_:))))
    label.addGestureRecognizer(UIRotationGestureRecognizer(target: self, action: #selector(textOverlayRotated(_:))))
    label.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(textOverlayTapped(_:))))
    let longPress = UILongPressGestureRecognizer(target: self, action: #selector(textOverlayLongPressed(_:)))
    longPress.minimumPressDuration = 0.35
    label.addGestureRecognizer(longPress)
    textOverlayContainer.addSubview(label)
    textLabels.append(label)
  }

  @objc private func textOverlayPanned(_ recognizer: UIPanGestureRecognizer) {
    guard let label = recognizer.view else { return }
    let translation = recognizer.translation(in: textOverlayContainer)
    let proposed = CGPoint(x: label.center.x + translation.x, y: label.center.y + translation.y)
    label.center = CGPoint(
      x: min(max(proposed.x, 34), textOverlayContainer.bounds.width - 34),
      y: min(max(proposed.y, 34), textOverlayContainer.bounds.height - 34)
    )
    recognizer.setTranslation(.zero, in: textOverlayContainer)
  }

  @objc private func textOverlayPinched(_ recognizer: UIPinchGestureRecognizer) {
    guard let label = recognizer.view else { return }
    label.transform = label.transform.scaledBy(x: recognizer.scale, y: recognizer.scale)
    recognizer.scale = 1
  }

  @objc private func textOverlayRotated(_ recognizer: UIRotationGestureRecognizer) {
    guard let label = recognizer.view else { return }
    label.transform = label.transform.rotated(by: recognizer.rotation)
    recognizer.rotation = 0
  }

  @objc private func textOverlayTapped(_ recognizer: UITapGestureRecognizer) {
    guard let label = recognizer.view as? UILabel else { return }
    presentTextEditor(for: label)
  }

  @objc private func textOverlayLongPressed(_ recognizer: UILongPressGestureRecognizer) {
    guard recognizer.state == .began, let label = recognizer.view as? UILabel else { return }
    textLabels.removeAll { $0 === label }
    UIView.animate(withDuration: 0.14, animations: {
      label.alpha = 0
      label.transform = label.transform.scaledBy(x: 0.82, y: 0.82)
    }, completion: { _ in
      label.removeFromSuperview()
    })
  }

  @objc private func adjustmentSliderChanged() {
    activeBrightness = Double(brightnessSlider.value)
    activeContrast = Double(contrastSlider.value)
    activeSaturation = Double(saturationSlider.value)
    applyCurrentPhotoPreview()
  }

  @objc private func openGallery() {
    guard !simpleCaptureUI else { return }
    guard capturedPhotos.isEmpty else {
      showTransientMessage("Tap Next to use the photos you took.")
      return
    }
    var configuration = PHPickerConfiguration(photoLibrary: .shared())
    configuration.filter = captureMode == .videoOnly ? .videos : captureMode == .photoOnly ? .images : .any(of: [.images, .videos])
    configuration.selectionLimit = allowsMultiplePhotoCapture || captureMode == .photoOnly ? maximumPhotoCount : 1
    configuration.preferredAssetRepresentationMode = .current
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    present(picker, animated: true)
  }

  @objc private func captureTouchDown() {
    UIView.animate(withDuration: 0.10) {
      self.shutterButton.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
    }
  }

  @objc private func captureTouchUp() {
    UIView.animate(withDuration: 0.12) {
      self.shutterButton.transform = .identity
    }
  }

  @objc private func capturePressed() {
    if capturedMedia != nil {
      retakeCapturedMedia()
      return
    }
    guard captureService.state == .ready || captureService.state == .recording else { return }
    if allowsMultiplePhotoCapture && selectedMode == .photo && capturedPhotos.count >= maximumPhotoCount {
      showTransientMessage("You can add up to \(maximumPhotoCount) photos here.")
      return
    }
    if captureService.state == .recording {
      captureService.shutter()
      return
    }
    MIRAApplePerformanceLogger.event("camera_shutter_tapped", detail: selectedMode.rawValue.lowercased())
    CaptroHaptics.light()
    showCaptureFeedback()
    if timerSetting.seconds > 0 {
      startCountdown(seconds: timerSetting.seconds) { [weak self] in
        self?.performCaptureAction()
      }
    } else {
      performCaptureAction()
    }
  }

  private func performCaptureAction() {
    guard deliveryGate.acceptsResult else { return }
    captureService.shutter()
  }

  private func showCaptureFeedback() {
    shutterFill.layer.removeAllAnimations()
    captureFlashView.layer.removeAllAnimations()
    UIView.animate(withDuration: 0.07, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
      self.shutterFill.transform = CGAffineTransform(scaleX: 0.82, y: 0.82)
      self.captureFlashView.alpha = 0.16
    } completion: { _ in
      UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
        self.shutterFill.transform = .identity
        self.captureFlashView.alpha = 0
      }
    }
  }

  private func startCountdown(seconds: Int, completion: @escaping () -> Void) {
    countdownTimer?.invalidate()
    countdownValue = seconds
    countdownLabel.text = "\(seconds)"
    countdownLabel.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
    countdownLabel.alpha = 0
    countdownLabel.isHidden = false
    CaptroHaptics.medium()
    UIView.animate(withDuration: 0.18) {
      self.countdownLabel.alpha = 1
      self.countdownLabel.transform = .identity
    }

    countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
      guard let self else { return }
      self.countdownValue -= 1
      if self.countdownValue <= 0 {
        timer.invalidate()
        self.countdownLabel.isHidden = true
        CaptroHaptics.success()
        completion()
      } else {
        self.countdownLabel.text = "\(self.countdownValue)"
        CaptroHaptics.light()
      }
    }
  }

  @objc private func flipCamera() {
    guard captureService.state == .ready else { return }
    CaptroHaptics.light()
    captureService.flip()
  }

  @objc private func focusAndExpose(_ recognizer: UITapGestureRecognizer) {
    if capturedMedia?.kind == .video {
      toggleReviewVideoPlayback()
      return
    }

    let point = recognizer.location(in: previewContainer)
    showFocusRing(at: point)
    let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: point)
    captureService.focus(at: devicePoint)
  }

  private func showFocusRing(at point: CGPoint) {
    focusRing.center = point
    focusRing.transform = CGAffineTransform(scaleX: 1.28, y: 1.28)
    focusRing.alpha = 1
    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
      self.focusRing.transform = .identity
    } completion: { _ in
      UIView.animate(withDuration: 0.24, delay: 0.42) {
        self.focusRing.alpha = 0
      }
    }
  }

  @objc private func pinchToZoom(_ recognizer: UIPinchGestureRecognizer) {
    switch recognizer.state {
    case .began:
      initialZoomFactor = captureService.zoom
    case .changed:
      captureService.setZoom(initialZoomFactor * recognizer.scale)
    default:
      break
    }
  }

  @objc private func retakeCapturedMedia() {
    guard deliveryGate.acceptsResult else { return }
    clearCapturedReviewState()
    captureService.discardResult()
    captureService.resume()
    CaptroHaptics.light()
  }

  private func clearCapturedReviewState() {
    cleanupReviewVideoPlayer()
    capturedMedia = nil
    lastAppliedEditedMediaSignature = nil
    resetInlineEdits()
    capturedImageView.image = nil
    setReviewMode(false)
  }

  @objc private func editCapturedMedia() {
    guard let capturedMedia else { return }
    CaptroHaptics.light()
    delegate?.storyCameraDidRequestEdit(capturedMedia, tool: .text)
  }

  @objc private func confirmCapturedMedia() {
    if !capturedPhotos.isEmpty {
      guard deliveryGate.handOff() else { return }
      delegate?.storyCameraDidPickGalleryMedia(capturedPhotos)
      capturedPhotos.removeAll()
      return
    }
    guard let capturedMedia, deliveryGate.acceptsResult else { return }
    let recipe = currentEditRecipe(for: capturedMedia)
    guard recipe.hasEdits else {
      guard deliveryGate.handOff() else { return }
      delegate?.storyCameraDidCapture(capturedMedia)
      clearCapturedReviewState()
      return
    }
    guard deliveryGate.beginExport() else { return }
    showExportState(true)
    Task { @MainActor in
      do {
        let finalMedia = try await exportInlineEditedMedia(from: capturedMedia, recipe: recipe)
        guard deliveryGate.finishExport() else { return }
        showExportState(false)
        delegate?.storyCameraDidCapture(finalMedia)
        clearCapturedReviewState()
      } catch {
        guard deliveryGate.retryExport() else { return }
        showExportState(false)
        showTransientMessage("Edits could not be applied. Try again.")
      }
    }
  }

  private func showCapturedMedia(_ media: MIRAPickedMedia, thumbnail: UIImage? = nil) {
    guard deliveryGate.acceptsResult else { return }
    if allowsMultiplePhotoCapture && media.kind == .image {
      capturedPhotos.append(media)
      captureService.discardResult()
      captureService.resume()
      nextButton.setTitle("Next (\(capturedPhotos.count))", for: .normal)
      nextButton.accessibilityLabel = "Continue with \(capturedPhotos.count) photos"
      nextButton.isHidden = false
      modeStack.isHidden = true
      showTransientMessage("\(capturedPhotos.count) of \(maximumPhotoCount) photos")
      return
    }
    captureService.suspend()
    if simpleCaptureUI {
      guard deliveryGate.handOff() else { return }
      delegate?.storyCameraDidCapture(media)
      return
    }
    cleanupReviewVideoPlayer()
    capturedMedia = media
    lastAppliedEditedMediaSignature = editedMediaSignature(media)
    resetInlineEdits(keepMedia: true)
    if media.kind == .image {
      let image = UIImage(data: media.data)
      capturedOriginalImage = image
      capturedImageView.image = image
      capturedPlayIcon.isHidden = true
      setReviewMode(true)
    } else if let thumbnail {
      capturedOriginalImage = nil
      capturedImageView.image = thumbnail
      setReviewMode(true)
      prepareReviewVideoPlayer(for: media)
    } else {
      capturedOriginalImage = nil
      capturedImageView.image = nil
      capturedImageView.backgroundColor = UIColor.black.withAlphaComponent(0.92)
      setReviewMode(true)
      prepareReviewVideoPlayer(for: media)
      makeVideoThumbnail(from: media.data) { [weak self] image in
        guard let self, self.capturedMedia?.fileName == media.fileName else { return }
        self.capturedImageView.image = image
      }
    }
  }

  private func prepareReviewVideoPlayer(for media: MIRAPickedMedia) {
    guard media.kind == .video else { return }

    let ext = URL(fileURLWithPath: media.fileName).pathExtension.isEmpty
      ? "mov"
      : URL(fileURLWithPath: media.fileName).pathExtension
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
    do {
      try media.data.write(to: url, options: [.atomic])
    } catch {
      showTransientMessage("Video preview is unavailable.")
      return
    }

    let player = AVPlayer(url: url)
    player.isMuted = true
    player.actionAtItemEnd = .pause

    let layer = AVPlayerLayer(player: player)
    layer.videoGravity = .resizeAspect
    layer.frame = capturedImageView.bounds
    layer.isHidden = true
    capturedImageView.layer.addSublayer(layer)

    reviewVideoURL = url
    reviewVideoPlayer = player
    reviewVideoLayer = layer
    reviewVideoEndObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: player.currentItem,
      queue: .main
    ) { [weak self] _ in
      self?.pauseReviewVideo(resetToStart: true)
    }
  }

  private func toggleReviewVideoPlayback() {
    guard let player = reviewVideoPlayer else {
      if let capturedMedia, capturedMedia.kind == .video {
        prepareReviewVideoPlayer(for: capturedMedia)
      }
      return
    }

    if player.timeControlStatus == .playing {
      pauseReviewVideo(resetToStart: false)
    } else {
      reviewVideoLayer?.isHidden = false
      capturedPlayIcon.isHidden = true
      if let duration = player.currentItem?.duration,
         duration.seconds.isFinite,
         player.currentTime().seconds >= duration.seconds {
        player.seek(to: .zero)
      }
      player.play()
    }
  }

  private func pauseReviewVideo(resetToStart: Bool) {
    reviewVideoPlayer?.pause()
    if resetToStart {
      reviewVideoPlayer?.seek(to: .zero)
    }
    reviewVideoLayer?.isHidden = true
    capturedPlayIcon.isHidden = capturedMedia?.kind != .video
  }

  private func cleanupReviewVideoPlayer() {
    reviewVideoPlayer?.pause()
    reviewVideoPlayer = nil
    reviewVideoLayer?.removeFromSuperlayer()
    reviewVideoLayer = nil
    if let reviewVideoEndObserver {
      NotificationCenter.default.removeObserver(reviewVideoEndObserver)
      self.reviewVideoEndObserver = nil
    }
    if let reviewVideoURL {
      try? FileManager.default.removeItem(at: reviewVideoURL)
      self.reviewVideoURL = nil
    }
  }

  private func resetInlineEdits(keepMedia: Bool = false) {
    activeFilter = .original
    activeBrightness = 0
    activeContrast = 1
    activeSaturation = 1
    brightnessSlider.value = 0
    contrastSlider.value = 1
    saturationSlider.value = 1
    inlineEditPanel.isHidden = true
    clearInlinePanel()
    textLabels.forEach { $0.removeFromSuperview() }
    textLabels.removeAll()
    if !keepMedia {
      capturedOriginalImage = nil
    }
  }

  private func currentEditRecipe(for media: MIRAPickedMedia) -> MIRANativeEditRecipe {
    MIRANativeEditRecipe(
      mediaId: media.fileName,
      mediaType: media.kind == .image ? .photo : .video,
      selectedFilter: activeFilter,
      brightness: activeBrightness,
      contrast: activeContrast,
      saturation: activeSaturation,
      textLayers: currentTextLayers()
    )
  }

  private func currentTextLayers() -> [MIRANativeTextLayer] {
    let bounds = textOverlayContainer.bounds
    guard bounds.width > 0, bounds.height > 0 else { return [] }
    return textLabels.enumerated().compactMap { index, label in
      guard let text = label.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
      let transform = label.transform
      let scale = max(0.5, min(3.2, sqrt(transform.a * transform.a + transform.c * transform.c)))
      let rotation = atan2(transform.b, transform.a)
      return MIRANativeTextLayer(
        text: text,
        x: label.center.x / bounds.width,
        y: label.center.y / bounds.height,
        scale: scale,
        rotation: rotation,
        colorHex: "#FFFFFF",
        fontSize: 34,
        alignment: "center",
        zIndex: index
      )
    }
  }

  private func applyCurrentPhotoPreview() {
    guard let capturedMedia, capturedMedia.kind == .image, let original = capturedOriginalImage else { return }
    let recipe = currentEditRecipe(for: capturedMedia)
    DispatchQueue.global(qos: .userInitiated).async {
      let preview = MIRANativeMediaEditorRenderer.applyPhotoFilter(to: original, recipe: recipe)
      DispatchQueue.main.async { [weak self] in
        guard let self, self.capturedMedia?.fileName == capturedMedia.fileName else { return }
        self.capturedImageView.image = preview
      }
    }
  }

  private func exportInlineEditedMedia(from media: MIRAPickedMedia, recipe: MIRANativeEditRecipe) async throws -> MIRAPickedMedia {
    switch media.kind {
    case .image:
      return try await MIRANativeMediaEditorExporter.exportPhoto(media: media, recipe: recipe)
    case .video:
      return try await MIRANativeMediaEditorExporter.exportVideo(media: media, recipe: recipe)
    }
  }

  private func showExportState(_ isExporting: Bool) {
    reviewBar.isUserInteractionEnabled = !isExporting
    reviewToolsStack.isUserInteractionEnabled = !isExporting
    if isExporting {
      loadingIndicator.startAnimating()
      loadingIndicator.isHidden = false
    } else {
      loadingIndicator.stopAnimating()
      loadingIndicator.isHidden = true
    }
  }

  func applyEditedMedia(_ media: MIRAPickedMedia) {
    let signature = editedMediaSignature(media)
    guard signature != lastAppliedEditedMediaSignature else { return }
    showCapturedMedia(media)
  }

  private func editedMediaSignature(_ media: MIRAPickedMedia) -> String {
    "\(media.fileName)-\(media.data.count)-\(media.editorMetadata?.appliedFilter ?? "none")-\(media.editorMetadata?.hasTextOverlay == true)"
  }

  private func makeVideoThumbnail(from data: Data, completion: @escaping (UIImage?) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
      try? data.write(to: url)
      defer { try? FileManager.default.removeItem(at: url) }
      let asset = AVAsset(url: url)
      let generator = AVAssetImageGenerator(asset: asset)
      generator.appliesPreferredTrackTransform = true
      let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil)
      let image = cgImage.map { UIImage(cgImage: $0) }
      DispatchQueue.main.async {
        completion(image)
      }
    }
  }

  private func loadRecentGalleryThumbnailIfAllowed() {
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard status == .authorized || status == .limited else { return }
    let options = PHFetchOptions()
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
    options.fetchLimit = 1
    let assets = PHAsset.fetchAssets(with: options)
    guard let asset = assets.firstObject else { return }
    let requestOptions = PHImageRequestOptions()
    requestOptions.deliveryMode = .opportunistic
    requestOptions.resizeMode = .fast
    imageManager.requestImage(
      for: asset,
      targetSize: CGSize(width: 120, height: 120),
      contentMode: .aspectFill,
      options: requestOptions
    ) { [weak self] image, _ in
      guard let self, let image else { return }
      self.galleryButton.setImage(image.withRenderingMode(.alwaysOriginal), for: .normal)
      self.galleryButton.imageView?.contentMode = .scaleAspectFill
      self.galleryButton.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
    }
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    if results.count > 1 && results.contains(where: { result in
      [UTType.movie.identifier, UTType.mpeg4Movie.identifier, UTType.quickTimeMovie.identifier]
        .contains(where: result.itemProvider.hasItemConformingToTypeIdentifier)
    }) {
      showTransientMessage("Choose photos together, or one video at a time.")
      return
    }
    guard let provider = results.first?.itemProvider else { return }
    let videoTypes = [UTType.movie.identifier, UTType.mpeg4Movie.identifier, UTType.quickTimeMovie.identifier]
    if captureMode != .photoOnly, let type = videoTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0) }) {
      provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, _ in
        guard let self, let url, let data = try? Data(contentsOf: url) else { return }
        DispatchQueue.main.async {
          let media = MIRAPickedMedia(data: data, kind: .video, fileName: "\(UUID().uuidString).mov", mimeType: "video/quicktime")
          self.showCapturedMedia(media)
        }
      }
      return
    }

    guard captureMode != .videoOnly else {
      DispatchQueue.main.async { self.showTransientMessage("Choose a video for Stories.") }
      return
    }
    if results.count > 1 {
      loadMultiplePickedImages(results)
      return
    }
    let imageType = provider.hasItemConformingToTypeIdentifier(UTType.png.identifier) ? UTType.png.identifier : UTType.image.identifier
    guard provider.hasItemConformingToTypeIdentifier(imageType) else { return }
    provider.loadDataRepresentation(forTypeIdentifier: imageType) { [weak self] data, _ in
      guard let self, let data else { return }
      DispatchQueue.main.async {
        let mimeType = imageType == UTType.png.identifier ? "image/png" : "image/jpeg"
        let extensionName = imageType == UTType.png.identifier ? "png" : "jpg"
        let media = MIRAPickedMedia(data: data, kind: .image, fileName: "\(UUID().uuidString).\(extensionName)", mimeType: mimeType)
        self.showCapturedMedia(media)
      }
    }
  }

  private func loadMultiplePickedImages(_ results: [PHPickerResult]) {
    let group = DispatchGroup()
    let lock = NSLock()
    var mediaItems: [(Int, MIRAPickedMedia)] = []
    for (index, result) in results.enumerated() {
      let provider = result.itemProvider
      let imageType = provider.hasItemConformingToTypeIdentifier(UTType.png.identifier) ? UTType.png.identifier : UTType.image.identifier
      guard provider.hasItemConformingToTypeIdentifier(imageType) else { continue }
      group.enter()
      provider.loadDataRepresentation(forTypeIdentifier: imageType) { data, _ in
        defer { group.leave() }
        guard let data else { return }
        let mimeType = imageType == UTType.png.identifier ? "image/png" : "image/jpeg"
        let extensionName = imageType == UTType.png.identifier ? "png" : "jpg"
        let media = MIRAPickedMedia(data: data, kind: .image, fileName: "\(UUID().uuidString).\(extensionName)", mimeType: mimeType)
        lock.lock()
        mediaItems.append((index, media))
        lock.unlock()
      }
    }
    group.notify(queue: .main) { [weak self] in
      guard let self, self.deliveryGate.acceptsResult else { return }
      if mediaItems.isEmpty {
        self.showTransientMessage("Photos could not be loaded. Try again.")
      } else {
        if self.simpleCaptureUI {
          guard self.deliveryGate.handOff() else { return }
          self.captureService.suspend()
        }
        self.delegate?.storyCameraDidPickGalleryMedia(mediaItems.sorted { $0.0 < $1.0 }.map { $0.1 })
      }
    }
  }

}

private final class MIRACameraGridOverlayView: UIView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isUserInteractionEnabled = false
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    backgroundColor = .clear
    isUserInteractionEnabled = false
  }

  override func draw(_ rect: CGRect) {
    guard let context = UIGraphicsGetCurrentContext() else { return }
    let guideRect = captureGuideRect(in: rect)
    let outerPath = UIBezierPath(roundedRect: guideRect, cornerRadius: 22)

    context.setStrokeColor(UIColor.white.withAlphaComponent(0.46).cgColor)
    context.setLineWidth(1.4)
    context.addPath(outerPath.cgPath)
    context.strokePath()

    context.setStrokeColor(UIColor.white.withAlphaComponent(0.24).cgColor)
    context.setLineWidth(0.75)

    for fraction in [CGFloat(1.0 / 3.0), CGFloat(2.0 / 3.0)] {
      let x = guideRect.minX + guideRect.width * fraction
      context.move(to: CGPoint(x: x, y: guideRect.minY))
      context.addLine(to: CGPoint(x: x, y: guideRect.maxY))

      let y = guideRect.minY + guideRect.height * fraction
      context.move(to: CGPoint(x: guideRect.minX, y: y))
      context.addLine(to: CGPoint(x: guideRect.maxX, y: y))
    }

    context.strokePath()
  }

  private func captureGuideRect(in rect: CGRect) -> CGRect {
    let insetRect = rect.insetBy(dx: 14, dy: 14)
    let targetRatio = CGFloat(3.0 / 4.0)
    let rectRatio = insetRect.width / max(insetRect.height, 1)
    if rectRatio > targetRatio {
      let width = insetRect.height * targetRatio
      return CGRect(
        x: insetRect.midX - width / 2,
        y: insetRect.minY,
        width: width,
        height: insetRect.height
      )
    }
    let height = insetRect.width / targetRatio
    return CGRect(
      x: insetRect.minX,
      y: insetRect.midY - height / 2,
      width: insetRect.width,
      height: height
    )
  }
}
