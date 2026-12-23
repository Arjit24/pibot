import UIKit

/// Shown when something rings and Pibot's page can't be, because the Pi is off.
final class RingView: UIView {
    var onAnswer: ((_ snooze: Int) -> Void)?
    private let words = UILabel()
    private let time = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.95, green: 0.95, blue: 0.93, alpha: 1)
        words.font = .systemFont(ofSize: 38, weight: .bold)
        time.font = .systemFont(ofSize: 22, weight: .semibold)
        for label in [words, time] {
            label.textColor = UIColor(white: 0.08, alpha: 1)
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        let done = button("Got it", 0), later = button("10 more min", 10)
        let buttons = UIStackView(arrangedSubviews: [done, later])
        buttons.spacing = 10
        buttons.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews: [time, words, buttons])
        stack.axis = .vertical
        stack.spacing = 24
        stack.setCustomSpacing(48, after: words)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            done.heightAnchor.constraint(equalToConstant: 60)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func button(_ title: String, _ snooze: Int) -> UIButton {
        let button = UIButton(configuration: .filled())
        button.configuration?.title = title
        button.configuration?.cornerStyle = .capsule
        button.configuration?.baseBackgroundColor = UIColor(white: 0.08, alpha: 1)
        button.configuration?.baseForegroundColor = .white
        button.addAction(UIAction { [weak self] _ in self?.onAnswer?(snooze) }, for: .touchUpInside)
        return button
    }

    func show(_ alarms: [Alarms.Alarm]) {
        words.text = alarms.map { $0.kind == "timer" ? ($0.label == "Timer" ? "Timer done." : "\($0.label) is done.") : $0.label }.joined(separator: "\n")
        time.text = Date().formatted(date: .omitted, time: .shortened)
    }
}
