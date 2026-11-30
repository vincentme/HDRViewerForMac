import Foundation

/// 信息面板的一行键值。
struct MetadataRow: Equatable {
    let label: String
    let value: String
}

/// 信息面板的一组内容，例如「图像」「拍摄」。
struct MetadataSection: Equatable {
    let title: String
    let rows: [MetadataRow]
}

/// 把 `ImageMetadata` 整理成侧边栏信息面板可展示的分组。
///
/// 当前只有文件与图像信息；EXIF（机身、镜头、曝光、拍摄时间）在第 3 期接入，
/// 届时在这里追加一组即可，面板本身不用改。
enum MetadataSummary {
    static func sections(
        fileName: String?,
        metadata: ImageMetadata?,
        fileURL: URL? = nil
    ) -> [MetadataSection] {
        guard let metadata else { return [] }

        var sections: [MetadataSection] = []

        var imageRows: [MetadataRow] = [
            MetadataRow(label: "尺寸", value: "\(metadata.width) × \(metadata.height)"),
            MetadataRow(label: "位深", value: "\(metadata.bitDepth)-bit"),
            MetadataRow(label: "帧", value: metadata.animation?.summary ?? "1 帧"),
            MetadataRow(label: "色彩空间", value: metadata.colorSpaceName),
            MetadataRow(label: "headroom", value: String(format: "%.2f×", metadata.contentHeadroom))
        ]

        if metadata.orientation != .up {
            imageRows.append(MetadataRow(label: "方向", value: metadata.orientationName))
        }

        if metadata.proxyFactor > 1 {
            let width = metadata.width / metadata.proxyFactor
            let height = metadata.height / metadata.proxyFactor
            imageRows.append(MetadataRow(label: "代理", value: "1/\(metadata.proxyFactor)（\(width) × \(height)）"))
        }

        sections.append(MetadataSection(title: "图像", rows: imageRows))

        if let exif = metadata.exif, !exif.isEmpty {
            var captureRows: [MetadataRow] = []
            if let camera = exif.camera { captureRows.append(MetadataRow(label: "机身", value: camera)) }
            if let lens = exif.lens { captureRows.append(MetadataRow(label: "镜头", value: lens)) }
            if let focal = exif.focalLength { captureRows.append(MetadataRow(label: "焦段", value: focal)) }
            if let aperture = exif.aperture { captureRows.append(MetadataRow(label: "光圈", value: aperture)) }
            if let shutter = exif.shutter { captureRows.append(MetadataRow(label: "快门", value: shutter)) }
            if let iso = exif.iso { captureRows.append(MetadataRow(label: "ISO", value: iso)) }
            if let date = exif.capturedAt { captureRows.append(MetadataRow(label: "拍摄时间", value: date)) }
            if !captureRows.isEmpty {
                sections.append(MetadataSection(title: "拍摄", rows: captureRows))
            }
        }

        // 文件放最后：名称、目录、大小、修改时间、格式。
        if let fileSection = fileSection(fileName: fileName, fileURL: fileURL) {
            sections.append(fileSection)
        }

        return sections
    }

    private static func fileSection(fileName: String?, fileURL: URL?) -> MetadataSection? {
        let name = fileURL?.lastPathComponent ?? fileName
        guard let name, !name.isEmpty else { return nil }

        var rows = [MetadataRow(label: "名称", value: name)]

        if let fileURL {
            let parent = fileURL.deletingLastPathComponent().lastPathComponent
            if !parent.isEmpty {
                rows.append(MetadataRow(label: "目录", value: parent))
            }

            if let values = try? fileURL.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey]
            ) {
                if let size = values.fileSize {
                    rows.append(MetadataRow(
                        label: "大小",
                        value: ByteCountFormatter.string(
                            fromByteCount: Int64(size),
                            countStyle: .file
                        )
                    ))
                }
                if let date = values.contentModificationDate {
                    rows.append(MetadataRow(label: "修改时间", value: dateFormatter.string(from: date)))
                }
            }

            let format = fileURL.pathExtension.uppercased()
            if !format.isEmpty {
                rows.append(MetadataRow(label: "格式", value: format))
            }
        }

        return MetadataSection(title: "文件", rows: rows)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}
