import GoogleMobileAds
import UIKit

/// RTL-aware Google AdMob NativeAdView card matching NALX's visual design (Light & Dark themes).
final class NalxAdMobNativeAdCardView: GoogleMobileAds.NativeAdView {
    private enum Palette {
        static let brandNavy = UIColor(red: 11/255, green: 42/255, blue: 85/255, alpha: 1)
        static let lightCardBg = UIColor(red: 255/255, green: 252/255, blue: 245/255, alpha: 1)
        static let lightBorder = UIColor(red: 252/255, green: 211/255, blue: 77/255, alpha: 1)
        static let lightMediaBg = UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 1)
        static let lightTitle = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1)
        static let lightBody = UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 1)
        static let lightAdvertiser = UIColor(red: 146/255, green: 64/255, blue: 14/255, alpha: 1)
        static let lightPrice = UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 1)

        static let darkCardBg = UIColor(red: 17/255, green: 28/255, blue: 45/255, alpha: 1)
        static let darkBorder = UIColor(red: 120/255, green: 53/255, blue: 15/255, alpha: 1)
        static let darkMediaBg = UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 1)
        static let darkTitle = UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: 1)
        static let darkBody = UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1)
        static let darkAdvertiser = UIColor(red: 252/255, green: 211/255, blue: 77/255, alpha: 1)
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
        label.text = "إعلان"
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

    private let advertiserLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    private let iconImgView: UIImageView = {
        let iv = UIImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.contentMode = .scaleAspectFill
        iv.layer.cornerRadius = 10
        iv.clipsToBounds = true
        return iv
    }()

    private let headlineLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 15, weight: .bold)
        label.numberOfLines = 2
        return label
    }()

    private let bodyLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13, weight: .regular)
        label.numberOfLines = 3
        return label
    }()

    private let adMediaView: GoogleMobileAds.MediaView = {
        let mv = GoogleMobileAds.MediaView()
        mv.translatesAutoresizingMaskIntoConstraints = false
        mv.layer.cornerRadius = 12
        mv.clipsToBounds = true
        return mv
    }()

    private let priceLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 13, weight: .bold)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return label
    }()

    private let ctaButton: UIButton = {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.isUserInteractionEnabled = false // GoogleMobileAds.NativeAdView intercepts touches
        btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        btn.setTitleColor(.white, for: .normal)
        btn.backgroundColor = Palette.brandNavy
        btn.layer.cornerRadius = 10
        btn.contentEdgeInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        return btn
    }()

    private var mediaHeightConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupHierarchy()
        setupConstraints()
        bindAdMobAssetOutlets()
        applyTheme(isDark: false)
    }

    required init?(coder: NSCoder) {
        fatalError("Use init(frame:) programmatically.")
    }

    func applyTheme(isDark: Bool) {
        cardContainer.backgroundColor = isDark ? Palette.darkCardBg : Palette.lightCardBg
        cardContainer.layer.borderColor = (isDark ? Palette.darkBorder : Palette.lightBorder).cgColor
        adMediaView.backgroundColor = isDark ? Palette.darkMediaBg : Palette.lightMediaBg
        headlineLabel.textColor = isDark ? Palette.darkTitle : Palette.lightTitle
        bodyLabel.textColor = isDark ? Palette.darkBody : Palette.lightBody
        advertiserLabel.textColor = isDark ? Palette.darkAdvertiser : Palette.lightAdvertiser
        priceLabel.textColor = isDark ? Palette.darkPrice : Palette.lightPrice
    }

    func populate(with ad: GoogleMobileAds.NativeAd, isDark: Bool) {
        headlineLabel.text = ad.headline
        bodyLabel.text = ad.body
        bodyLabel.isHidden = (ad.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let adv = (ad.advertiser ?? ad.store ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        advertiserLabel.text = adv
        advertiserLabel.isHidden = adv.isEmpty

        if let iconImage = ad.icon?.image {
            iconImgView.image = iconImage
            iconImgView.isHidden = false
        } else {
            iconImgView.image = nil
            iconImgView.isHidden = true
        }

        let priceStr = (ad.price ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        priceLabel.text = priceStr
        priceLabel.isHidden = priceStr.isEmpty

        let cta = (ad.callToAction ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        ctaButton.setTitle(cta.isEmpty ? "المزيد" : cta, for: .normal)
        ctaButton.isHidden = cta.isEmpty

        let hasMedia = ad.mediaContent.hasVideoContent || ad.mediaContent.aspectRatio > 0 || !(ad.images ?? []).isEmpty
        adMediaView.mediaContent = ad.mediaContent
        adMediaView.isHidden = !hasMedia
        mediaHeightConstraint?.isActive = hasMedia

        applyTheme(isDark: isDark)
        self.nativeAd = ad
    }

    func measureFittedHeight(forWidth width: CGFloat) -> CGFloat {
        let clampedWidth = max(240, width)
        let targetSize = CGSize(width: clampedWidth, height: UIView.layoutFittingCompressedSize.height)
        let size = systemLayoutSizeFitting(
            targetSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return max(136, min(460, ceil(size.height)))
    }

    private func setupHierarchy() {
        backgroundColor = .clear
        addSubview(cardContainer)
        cardContainer.addSubview(mainStack)

        let topSpacer = UIView()
        topSpacer.translatesAutoresizingMaskIntoConstraints = false
        topSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        topStack.addArrangedSubview(sponsoredBadge)
        topStack.addArrangedSubview(advertiserLabel)
        topStack.addArrangedSubview(topSpacer)

        textStack.addArrangedSubview(headlineLabel)
        textStack.addArrangedSubview(bodyLabel)

        headerStack.addArrangedSubview(iconImgView)
        headerStack.addArrangedSubview(textStack)

        let footerSpacer = UIView()
        footerSpacer.translatesAutoresizingMaskIntoConstraints = false
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        footerStack.addArrangedSubview(priceLabel)
        footerStack.addArrangedSubview(footerSpacer)
        footerStack.addArrangedSubview(ctaButton)

        mainStack.addArrangedSubview(topStack)
        mainStack.addArrangedSubview(headerStack)
        mainStack.addArrangedSubview(adMediaView)
        mainStack.addArrangedSubview(footerStack)
    }

    private func setupConstraints() {
        let mediaHeight = adMediaView.heightAnchor.constraint(
            equalTo: adMediaView.widthAnchor,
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

            iconImgView.widthAnchor.constraint(equalToConstant: 46),
            iconImgView.heightAnchor.constraint(equalToConstant: 46),

            mediaHeight,
            ctaButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
        ])
    }

    private func bindAdMobAssetOutlets() {
        headlineView = headlineLabel
        bodyView = bodyLabel
        callToActionView = ctaButton
        iconView = iconImgView
        advertiserView = advertiserLabel
        priceView = priceLabel
        mediaView = adMediaView
    }
}
