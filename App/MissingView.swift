import UIKit

/// Shown when the Pi doesn't answer.
final class MissingView: UIView {
    var onRetry: (() -> Void)?
    var onSettings: (() -> Void)?

    var isLooking = false {
        didSet {
            tryAgain.configuration?.title = isLooking ? "Looking…" : "Try again"
            tryAgain.configuration?.showsActivityIndicator = isLooking
            tryAgain.isEnabled = !isLooking
        }
    }

    /// The next reminder, because the phone still rings without the Pi.
    var upcoming: Alarms.Alarm? {
        didSet {
            guard let alarm = upcoming else { return reminder.text = nil }
            let day = Date(timeIntervalSince1970: alarm.due)
            reminder.text = "Still set: \(alarm.label), " + day.formatted(date: Calendar.current.isDateInToday(day) ? .omitted : .abbreviated, time: .shortened)
        }
    }

    private let reminder = UILabel()
    private let tryAgain = UIButton(configuration: .filled())

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground

        let title = label("Can't find the AI Box", .title1)
        let help = label("Check that it's on, and that this phone is on your home Wi-Fi.", .body)
        let permission = label(
            "First time here? The phone also has to allow it: Settings > Pibot > Local Network.", .footnote)
        permission.textColor = .secondaryLabel

        tryAgain.configuration?.title = "Try again"
        tryAgain.configuration?.buttonSize = .large
        tryAgain.configuration?.imagePadding = 8
        tryAgain.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .touchUpInside)

        let settings = UIButton(configuration: .plain())
        settings.configuration?.title = "Settings"
        settings.addAction(UIAction { [weak self] _ in self?.onSettings?() }, for: .touchUpInside)

        reminder.font = .preferredFont(forTextStyle: .headline)
        reminder.numberOfLines = 0
        reminder.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [title, help, reminder, tryAgain, settings, permission])
        stack.axis = .vertical
        stack.spacing = 16
        stack.setCustomSpacing(24, after: reminder)
        stack.setCustomSpacing(4, after: tryAgain)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -32)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func label(_ text: String, _ style: UIFont.TextStyle) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        return label
    }
}
