import AVFoundation
import UIKit

/// Choose who speaks for Pibot, and where the Pi is.
final class SettingsViewController: UITableViewController {
    /// Called when the screen closes. True when the address was changed.
    var onClose: ((Bool) -> Void)?

    private enum Section: Int, CaseIterable { case own, voices, pi, ear, address }

    private let speaker: Speaker
    private let voices = Speaker.voices
    private var addressChanged = false

    init(speaker: Speaker) {
        self.speaker = speaker
        super.init(style: .insetGrouped)
        title = "Pibot settings"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Runs for Done and for a swipe down, but not when a pop-up covers the screen.
        if navigationController?.isBeingDismissed ?? true { onClose?(addressChanged) }
    }

    // MARK: Table

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .voices: return voices.count
        case .ear: return 2
        default: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .own: return "Pibot's own voice"
        case .voices: return "iPhone voices"
        case .pi: return "Pi voice"
        case .ear: return "Hold to talk"
        case .address: return "AI Box address"
        case nil: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .own:
            return "Made on this phone, without the internet or the Pi. The mouth follows this voice most closely."
        case .ear:
            return "Both work without the internet. Apple's needs its dictation files; if they're missing, Pibot listens by itself."
        case .voices:
            return "Tap one to hear it. For better ones, download an Enhanced or Premium voice in "
                + "Settings > Accessibility > Spoken Content > Voices."
        case .pi:
            return "The Pi makes the sound, which gives it more work. Choose which one under Change look."
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        let usesPi = Settings.voice == Settings.piVoice
        let usesOwn = Settings.voice == Settings.ownVoice

        switch Section(rawValue: indexPath.section) {
        case .own:
            content.text = "Bubbly"
            cell.accessoryType = usesOwn ? .checkmark : .none
        case .ear:
            content.text = indexPath.row == 0 ? "Apple's, then Pibot's" : "Only Pibot's"
            cell.accessoryType = (Settings.ear == Settings.ownEar) == (indexPath.row == 1) ? .checkmark : .none
        case .voices:
            let voice = voices[indexPath.row]
            content.text = voice.name
            content.secondaryText = detail(voice)
            let isChosen = !usesPi && !usesOwn && voice.identifier == Speaker.chosenVoice()?.identifier
            cell.accessoryType = isChosen ? .checkmark : .none
        case .pi:
            content.text = "Use the Pi's voice"
            cell.accessoryType = usesPi ? .checkmark : .none
        default:
            content.text = Settings.address.absoluteString
            cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .own:
            Settings.voice = Settings.ownVoice
            speaker.sampleOwn()
            tableView.reloadData()
        case .ear:
            Settings.ear = indexPath.row == 1 ? Settings.ownEar : nil
            tableView.reloadData()
        case .voices:
            let voice = voices[indexPath.row]
            Settings.voice = voice.identifier
            speaker.sample(voice)
            tableView.reloadData()
        case .pi:
            speaker.stopSample()
            Settings.voice = Settings.piVoice
            tableView.reloadData()
        default:
            askForAddress()
        }
    }

    private func detail(_ voice: AVSpeechSynthesisVoice) -> String {
        let region = Locale(identifier: voice.language).region
            .flatMap { Locale.current.localizedString(forRegionCode: $0.identifier) } ?? voice.language
        switch voice.quality {
        case .premium: return region + ", Premium"
        case .enhanced: return region + ", Enhanced"
        default: return region
        }
    }

    // MARK: Address

    private func askForAddress() {
        let alert = UIAlertController(
            title: "AI Box address", message: "Usually \(Settings.defaultAddress)", preferredStyle: .alert)
        alert.addTextField { field in
            field.text = Settings.address.absoluteString
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
            guard let self = self,
                  let address = Settings.address(from: alert?.textFields?.first?.text ?? ""),
                  address != Settings.address
            else { return }
            Settings.address = address
            self.addressChanged = true
            self.tableView.reloadData()
        })
        present(alert, animated: true)
    }
}
