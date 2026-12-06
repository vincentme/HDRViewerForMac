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
        fileURL: URL? = nil,
        fileSize: Int64? = nil,
        modificationDate: Date? = nil
    ) -> [MetadataSection] {
        guard let metadata else { return [] }

        var sections: [MetadataSection] = []

        var imageRows: [MetadataRow] = [
            MetadataRow(label: L10n.t("尺寸", "Dimensions"), value: "\(metadata.width) × \(metadata.height)"),
            MetadataRow(label: L10n.t("位深", "Bit depth"), value: metadata.bitDepthDescription),
            MetadataRow(label: L10n.t("帧", "Frames"), value: metadata.animation?.summary ?? L10n.t("1 帧", "1 frame")),
            MetadataRow(label: L10n.t("色彩空间", "Color space"), value: metadata.colorSpaceDisplayName)
        ]

        if metadata.orientation != .up {
            imageRows.append(MetadataRow(label: L10n.t("方向", "Orientation"), value: metadata.orientationName))
        }

        if metadata.proxyFactor > 1 {
            let width = metadata.width / metadata.proxyFactor
            let height = metadata.height / metadata.proxyFactor
            imageRows.append(MetadataRow(
                label: L10n.t("代理", "Proxy"),
                value: L10n.proxy(width: width, height: height, factor: metadata.proxyFactor)
            ))
        }

        sections.append(MetadataSection(title: L10n.t("图像", "Image"), rows: imageRows))

        if let exif = metadata.exif, !exif.isEmpty {
            var captureRows: [MetadataRow] = []
            if let camera = exif.camera { captureRows.append(MetadataRow(label: L10n.t("机身", "Camera"), value: camera)) }
            if let lens = exif.lens { captureRows.append(MetadataRow(label: L10n.t("镜头", "Lens"), value: lens)) }
            if let focal = exif.focalLength { captureRows.append(MetadataRow(label: L10n.t("焦段", "Focal length"), value: focal)) }
            if let aperture = exif.aperture { captureRows.append(MetadataRow(label: L10n.t("光圈", "Aperture"), value: aperture)) }
            if let shutter = exif.shutter { captureRows.append(MetadataRow(label: L10n.t("快门", "Shutter"), value: shutter)) }
            if let iso = exif.iso { captureRows.append(MetadataRow(label: "ISO", value: iso)) }
            if let date = exif.capturedAt { captureRows.append(MetadataRow(label: L10n.t("拍摄时间", "Captured"), value: date)) }
            if !captureRows.isEmpty {
                sections.append(MetadataSection(title: L10n.t("拍摄", "Capture"), rows: captureRows))
            }
        }

        // 文件放最后：名称、目录、大小、修改时间、格式。
        if let fileSection = fileSection(
            fileName: fileName,
            fileURL: fileURL,
            fileSize: fileSize,
            modificationDate: modificationDate
        ) {
            sections.append(fileSection)
        }

        return sections
    }

    private static func fileSection(
        fileName: String?,
        fileURL: URL?,
        fileSize: Int64?,
        modificationDate: Date?
    ) -> MetadataSection? {
        let name = fileURL?.lastPathComponent ?? fileName
        guard let name, !name.isEmpty else { return nil }

        var rows = [MetadataRow(label: L10n.t("名称", "Name"), value: name)]

        if let fileURL {
            let parent = fileURL.deletingLastPathComponent().lastPathComponent
            if !parent.isEmpty {
                rows.append(MetadataRow(label: L10n.t("所在目录", "Folder"), value: parent))
            }

            // 列表里的 ImageItem 已经带文件大小与修改时间，优先直接使用；
            // 只有调用方没提供时才 stat 一次。
            var size = fileSize
            var modified = modificationDate
            if size == nil || modified == nil {
                if let values = try? fileURL.resourceValues(
                    forKeys: [.fileSizeKey, .contentModificationDateKey]
                ) {
                    if size == nil {
                        size = values.fileSize.map(Int64.init)
                    }
                    if modified == nil {
                        modified = values.contentModificationDate
                    }
                }
            }

            if let size {
                rows.append(MetadataRow(
                    label: L10n.t("大小", "Size"),
                    value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                ))
            }
            if let modified {
                rows.append(MetadataRow(
                    label: L10n.t("修改时间", "Modified"),
                    value: dateFormatter.string(from: modified)
                ))
            }

            let format = fileURL.pathExtension.uppercased()
            if !format.isEmpty {
                rows.append(MetadataRow(label: L10n.t("格式", "Format"), value: format))
            }
        }

        return MetadataSection(title: L10n.t("文件", "File"), rows: rows)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}
