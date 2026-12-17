import AVFoundation
import Foundation

/// Everything the song details page (F) shows that isn't in tracks.json:
/// the audio format, read from the file, plus tags the importer doesn't keep.
enum TrackInfo {
    static func load(_ url: URL) async -> [String: Any] {
        var d: [String: Any] = [
            "ext": url.pathExtension.uppercased(),
            "path": (url.path as NSString).abbreviatingWithTildeInPath,
        ]
        guard FileManager.default.fileExists(atPath: url.path) else { return d }

        if let f = try? AVAudioFile(forReading: url) {
            d["sr"] = f.fileFormat.sampleRate
            d["ch"] = Int(f.fileFormat.channelCount)
        }

        let asset = AVURLAsset(url: url)
        if let track = try? await asset.loadTracks(withMediaType: .audio).first {
            if let r = try? await track.load(.estimatedDataRate), r > 0 { d["br"] = Double(r) }
            if let fd = try? await track.load(.formatDescriptions).first {
                let sub = CMFormatDescriptionGetMediaSubType(fd)
                d["codec"] = codecName(sub)
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                    if asbd.mBitsPerChannel > 0 { d["bits"] = Int(asbd.mBitsPerChannel) }
                    else if sub == kAudioFormatAppleLossless {
                        // ALAC keeps its bit depth in the format flags (1 = 16-bit … 4 = 32-bit).
                        let bits = [1: 16, 2: 20, 3: 24, 4: 32][Int(asbd.mFormatFlags)]
                        if let bits { d["bits"] = bits }
                    }
                }
            }
        }

        // Tags, from whichever format the file uses (iTunes/MP4 or ID3).
        if let items = try? await asset.load(.metadata) {
            func first(_ ids: [AVMetadataIdentifier]) async -> String? {
                for id in ids {
                    for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id) {
                        if let s = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                            return s
                        }
                    }
                }
                return nil
            }
            let tags: [(String, [AVMetadataIdentifier])] = [
                ("composer", [.iTunesMetadataComposer, .id3MetadataComposer, .commonIdentifierCreator]),
                ("comment", [.iTunesMetadataUserComment, .id3MetadataComments]),
                ("bpm", [.iTunesMetadataBeatsPerMin, .id3MetadataBeatsPerMinute]),
                ("label", [.iTunesMetadataPublisher, .id3MetadataPublisher, .commonIdentifierPublisher]),
                ("copyright", [.iTunesMetadataCopyright, .id3MetadataCopyright, .commonIdentifierCopyrights]),
                ("encoder", [.iTunesMetadataEncodingTool, .id3MetadataEncodedWith, .commonIdentifierSoftware]),
                ("grouping", [.iTunesMetadataGrouping, .id3MetadataContentGroupDescription]),
            ]
            for (key, ids) in tags {
                if let v = await first(ids) { d[key] = v }
            }
        }
        return d
    }

    private static func codecName(_ sub: FourCharCode) -> String {
        switch sub {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD: return "AAC"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatAppleLossless: return "Apple Lossless"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatLinearPCM: return "PCM"
        case kAudioFormatOpus: return "Opus"
        case kAudioFormatAC3: return "AC-3"
        default:
            let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((sub >> $0) & 0xff))) }
            return String(chars).trimmingCharacters(in: .whitespaces)
        }
    }
}
