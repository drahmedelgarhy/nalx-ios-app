import UIKit
@preconcurrency import YandexMobileAds

/// RTL-aware Native Ad Card matching NALX's visual identity (Light & Dark themes)
/// and binding all required `YandexMobileAds.NativeAdView` assets per SDK 8.8.0.
final class NalxNativeAdCardView: YandexMobileAds.NativeAdView {
    private enum Palette {
        static let brandNavy = UIColor(red: 11/255, green: 42/255, blue: 85/255, alpha: 1)
        static let lightCardBg = UIColor(red: 255/255, green: 252/255, blue: 245/255, alpha: 1)
        static let lightBorder = UIColor(red: 252/255, green: 211/255, blue: 77/255, alpha: 1)
        static let lightMediaBg = UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 1)
        static let lightTitle = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1)
        static let lightBody = UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 1)
        static let lightDomain = UIColor(red: 146/255, green: 64/255, blue: 14/255, alpha: 1)
        static let lightPrice = UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 1)

        static let darkCardBg = UIColor(red: 17/255, green: 28/255, blue: 45/255, alpha: 1)
        static let darkBorder = UIColor(red: 120/255, green: 53/255, blue: 15/255, alpha: 1)
        static let darkMediaBg = UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 1)
        static let darkTitle = UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: 1)
        static let darkBody = UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1)
        static let darkDomain = UIColor(red: 252/255, green: 211/255, blue: 77/255, alpha: 1)
        static let darkPrice = UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 1)

        static let badgeBg = UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 1)
    }

    private let cardContainer: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.layer.cornerRadius = 16
        view.layer.borderWidth = 1
        view.clipsToBounds = true
        return view
    }()

    private let mainStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 8
        return stack
    }()

    private let topStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        return stack
    }()

    private let headerStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 10
        stack.alignment = .top
        return stack
    }()

    private let textStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 4
        return stack
    }()

    private let footerStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 8
        stack.alignment = .center
        return stack
    }()

    private let sponsoredBadge: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11, weight: .bold)
        label.textColor = Palette.lightTitle
        label.backgroundColor = Palette.badgeBg
        label.layer.cornerRadius = 6
        label.clipsToBounds = true
        label.textAlignment = .center
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()

    private let ageBadge: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }()

    private let faviconView: UIImageView = {
        let iv = UIImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.contentMode = .scaleAspectFit
        return iv
    }()

    private let domainText: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    private let feedbackBtn: UIButton = {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        return btn
    }()

    private let iconView: UIImageView = {
        let iv = UIImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.contentMode = .scaleAspectFill
        iv.layer.cornerRadius = 10
        iv.clipsToBounds = true
        return iv
    }()

    private let titleText: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 15, weight: .bold)
        label.numberOfLines = 2
        return label
    }()

    private let bodyText: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13, weight: .regular)
        label.numberOfLines = 3
        return label
    }()

    private let mediaContainer: YandexMobileAds.NativeMediaView = {
        let mv = YandexMobileAds.NativeMediaView()
        mv.translatesAutoresizingMaskIntoConstraints = false
        mv.layer.cornerRadius = 12
        mv.clipsToBounds = true
        return mv
    }()

    private let priceText: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13, weight: .bold)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return label
    }()

    private let reviewText: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11, weight: .regular)
        return label
    }()

    private let ctaBtn: UIButton = {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        btn.setTitleColor(.white, for: .normal)
        btn.backgroundColor = Palette.brandNavy
        btn.layer.cornerRadius = 10
        btn.contentEdgeInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        return btn
    }()

    private let warningText: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11, weight: .regular)
        label.numberOfLines = 0
        return label
    }()

    private var mediaHeightConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
        setupConstraints()
        bindYandexAssets()
        applyTheme(isDark: false)
    }

    required init?(coder: NSCoder) {
        fatalError("Use init(frame:) programmatically.")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        iconView.isHidden = iconView.image == nil
        faviconView.isHidden = faviconView.image == nil
        ageBadge.isHidden = (ageBadge.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        warningText.isHidden = (warningText.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        priceText.isHidden = (priceText.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        reviewText.isHidden = (reviewText.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func applyTheme(isDark: Bool) {
        cardContainer.backgroundColor = isDark ? Palette.darkCardBg : Palette.lightCardBg
        cardContainer.layer.borderColor = (isDark ? Palette.darkBorder : Palette.lightBorder).cgColor
        mediaContainer.backgroundColor = isDark ? Palette.darkMediaBg : Palette.lightMediaBg
        titleText.textColor = isDark ? Palette.darkTitle : Palette.lightTitle
        bodyText.textColor = isDark ? Palette.darkBody : Palette.lightBody
        domainText.textColor = isDark ? Palette.darkDomain : Palette.lightDomain
        priceText.textColor = isDark ? Palette.darkPrice : Palette.lightPrice
        reviewText.textColor = isDark ? Palette.darkBody : Palette.lightBody
        ageBadge.textColor = isDark ? Palette.darkBody : Palette.lightBody
        warningText.textColor = isDark ? Palette.darkBody : Palette.lightBody
    }

    func updateMediaVisibility(hasMedia: Bool) {
        mediaContainer.isHidden = !hasMedia
        mediaHeightConstraint?.isActive = hasMedia
    }

    /// Computes exact fitted card height for a given container width so the web slot matches 1:1.
    func measureFittedHeight(forWidth width: CGFloat) -> CGFloat {
        let clampedWidth = max(240, width)
        let targetSize = CGSize(width: clampedWidth, height: UIView.layoutFittingCompressedSize.height)
        let size = systemLayoutSizeFitting(
            targetSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return max(132, min(460, ceil(size.height)))
    }

    private func setupHierarchy() {
        backgroundColor = .clear
        addSubview(cardContainer)
        cardContainer.addSubview(mainStack)

        let spacer = UIView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        topStack.addArrangedSubview(sponsoredBadge)
        topStack.addArrangedSubview(ageBadge)
        topStack.addArrangedSubview(faviconView)
        topStack.addArrangedSubview(domainText)
        topStack.addArrangedSubview(spacer)
        topStack.addArrangedSubview(feedbackBtn)

        textStack.addArrangedSubview(titleText)
        textStack.addArrangedSubview(bodyText)

        headerStack.addArrangedSubview(iconView)
        headerStack.addArrangedSubview(textStack)

        let footerSpacer = UIView()
        footerSpacer.translatesAutoresizingMaskIntoConstraints = false
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        footerStack.addArrangedSubview(priceText)
        footerStack.addArrangedSubview(reviewText)
        footerStack.addArrangedSubview(footerSpacer)
        footerStack.addArrangedSubview(ctaBtn)

        mainStack.addArrangedSubview(topStack)
        mainStack.addArrangedSubview(headerStack)
        mainStack.addArrangedSubview(mediaContainer)
        mainStack.addArrangedSubview(footerStack)
        mainStack.addArrangedSubview(warningText)
    }

    private func setupConstraints() {
        let mediaHeight = mediaContainer.heightAnchor.constraint(
            equalTo: mediaContainer.widthAnchor,
            multiplier: 9.0 / 16.0
        )
        mediaHeight.priority = .defaultHigh
        mediaHeightConstraint = mediaHeight

        NSLayoutConstraint.activate([
            cardContainer.topAnchor.constraint(equalTo: topAnchor),
            cardContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

            mainStack.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: 12),
            mainStack.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            mainStack.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),
            mainStack.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor, constant: -12),

            sponsoredBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            sponsoredBadge.heightAnchor.constraint(equalToConstant: 20),

            faviconView.widthAnchor.constraint(equalToConstant: 16),
            faviconView.heightAnchor.constraint(equalToConstant: 16),

            feedbackBtn.widthAnchor.constraint(equalToConstant: 26),
            feedbackBtn.heightAnchor.constraint(equalToConstant: 26),

            iconView.widthAnchor.constraint(equalToConstant: 46),
            iconView.heightAnchor.constraint(equalToConstant: 46),

            mediaHeight,
            ctaBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
        ])
    }

    private func bindYandexAssets() {
        ageLabel = ageBadge
        bodyLabel = bodyText
        callToActionButton = ctaBtn
        domainLabel = domainText
        faviconImageView = faviconView
        feedbackButton = feedbackBtn
        iconImageView = iconView
        mediaView = mediaContainer
        priceLabel = priceText
        reviewCountLabel = reviewText
        sponsoredLabel = sponsoredBadge
        titleLabel = titleText
        warningLabel = warningText
    }
}
