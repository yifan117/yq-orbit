extension DiscoverBuiltIn {
    static let audio = DiscoverBuiltIn(
        id: "audio",
        title: "Audio & mic",
        symbol: "waveform",
        alternative: "SoundSource",
        summary: "Switch devices and adjust supported levels.",
        details: "Choose an input or output and adjust levels on supported devices. This comparison covers device controls only. The experimental per-app mixer is a separate, credited Utilities feature.",
        enableHint: "Enable adds device controls to My tools. It leaves the experimental mixer off.",
        sourcePath: "Sources/Orbit/AudioWorkspace.swift",
        keywords: ["audio", "mic", "microphone", "input", "output", "volume", "mute", "speakers", "headphones", "sound"]
    )
}
