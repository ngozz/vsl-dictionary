// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Vietnamese (`vi`).
class AppLocalizationsVi extends AppLocalizations {
  AppLocalizationsVi([String locale = 'vi']) : super(locale);

  @override
  String get appTitle => 'Từ điển Ký hiệu';

  @override
  String get appWindowTitle => 'Từ điển Ký hiệu Việt Nam';

  @override
  String get favoritesShow => 'Xem yêu thích';

  @override
  String get favoritesHide => 'Xem tất cả';

  @override
  String get settingsTooltip => 'Cài đặt';

  @override
  String get searchHint => 'Tìm từ…';

  @override
  String searchNoResults(String query) {
    return 'Không tìm thấy “$query”';
  }

  @override
  String get favoritesEmpty => 'Chưa có từ nào được yêu thích';

  @override
  String loadError(String error) {
    return 'Lỗi tải dữ liệu:\n$error';
  }

  @override
  String get cdnUnavailable => 'Hiện không thể tải video về máy.';

  @override
  String get searchFavoritesHint => 'Tìm trong yêu thích…';

  @override
  String searchNoFavoriteResults(String query) {
    return 'Không có từ yêu thích nào khớp với “$query”';
  }

  @override
  String get tabAll => 'Tất cả';

  @override
  String get tabWords => 'Từ vựng';

  @override
  String get tabNumbers => 'Số đếm';

  @override
  String get tabAlphabet => 'Bảng chữ cái';

  @override
  String get settingsTitle => 'Cài đặt';

  @override
  String get settingsRegion => 'Vùng ký hiệu mặc định';

  @override
  String get regionNorth => 'Bắc';

  @override
  String get regionCentral => 'Trung';

  @override
  String get regionSouth => 'Nam';

  @override
  String get settingsTheme => 'Giao diện';

  @override
  String get themeDark => 'Tối';

  @override
  String get themeBlack => 'Đen';

  @override
  String get themeLight => 'Sáng';

  @override
  String get settingsLanguage => 'Ngôn ngữ';

  @override
  String get languageVietnamese => 'Tiếng Việt';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageMixed => 'Kết hợp';

  @override
  String get settingsDownloads => 'Tải xuống & cập nhật';

  @override
  String downloadedSummary(int done, int total, String size) {
    return 'Đã tải: $done/$total video ($size)';
  }

  @override
  String get checkUpdates => 'Kiểm tra cập nhật khi mở ứng dụng';

  @override
  String get checkUpdatesOff =>
      'Tắt = app hoàn toàn ngoại tuyến sau khi đã tải';

  @override
  String get downloadAll => 'Tải toàn bộ từ điển';

  @override
  String get checkNow => 'Kiểm tra cập nhật';

  @override
  String get deleteDownloaded => 'Xoá dữ liệu đã tải';

  @override
  String get replayIntro => 'Xem lại hướng dẫn';

  @override
  String wordCount(int count) {
    return 'Số từ: $count';
  }

  @override
  String get dataCredit => 'Dữ liệu từ dự án “NgonTay”.';

  @override
  String get allDownloaded => 'Toàn bộ nội dung đã được tải về máy.';

  @override
  String get nothingDownloaded => 'Chưa bắt đầu tải.';

  @override
  String downloadStarted(int count) {
    return 'Đã bắt đầu tải $count video…';
  }

  @override
  String deletedVideos(int count) {
    return 'Đã xoá $count video.';
  }

  @override
  String updateCheckFailed(String error) {
    return 'Không thể kiểm tra: $error';
  }

  @override
  String get upToDate => 'Nội dung đã là bản mới nhất.';

  @override
  String bannerDeleting(int done, int total) {
    return 'Đang xoá $done/$total video…';
  }

  @override
  String get bannerCanceling => 'Đang huỷ tải…';

  @override
  String bannerDownloading(int done, int total) {
    return 'Đang tải $done/$total video…';
  }

  @override
  String get cancel => 'Huỷ';

  @override
  String batchDone(int count) {
    return 'Đã tải xong $count video.';
  }

  @override
  String batchFailed(int failed, int total) {
    return '$failed/$total video tải không thành công.';
  }

  @override
  String get retry => 'Thử lại';

  @override
  String downloadAllInterrupted(int count) {
    return 'Tải toàn bộ bị gián đoạn — còn $count video. Tiếp tục?';
  }

  @override
  String get resume => 'Tiếp tục';

  @override
  String get cancelBatchTitle => 'Dừng tải xuống?';

  @override
  String cancelBatchBody(int count) {
    return 'Còn $count video chưa tải xong. Các video đã tải vẫn được giữ lại.';
  }

  @override
  String get keepDownloading => 'Tiếp tục tải';

  @override
  String get stopDownloading => 'Dừng tải';

  @override
  String get deleteTitle => 'Xoá dữ liệu đã tải';

  @override
  String deleteBody(int count, String size) {
    return 'Xoá $count video đã tải (~$size)? Video sẽ phát trực tuyến từ CDN.';
  }

  @override
  String get deleteCancelsDownloads => 'Các lượt tải đang chạy cũng sẽ bị huỷ.';

  @override
  String get delete => 'Xoá';

  @override
  String get batchTitle => 'Tải xuống nội dung';

  @override
  String batchBody(int count, String size) {
    return 'Sẽ tải $count video (~$size).\nNên dùng Wi-Fi. Tiếp tục?';
  }

  @override
  String get later => 'Để sau';

  @override
  String get download => 'Tải';

  @override
  String get noWifiTitle => 'Không thấy Wi-Fi';

  @override
  String noWifiBody(String size) {
    return 'Thiết bị đang dùng dữ liệu di động. Tiếp tục tải (~$size)?';
  }

  @override
  String get continueLabel => 'Tiếp tục';

  @override
  String get updateTitle => 'Có bản cập nhật nội dung';

  @override
  String updateBody(int count, String size) {
    return '$count video có bản mới (~$size). Cập nhật để dùng bản mới nhất.';
  }

  @override
  String get update => 'Cập nhật';

  @override
  String updateStarted(int count) {
    return 'Đang tải lại $count video cập nhật…';
  }

  @override
  String get meaning => 'Nghĩa';

  @override
  String get replay => 'Phát lại';

  @override
  String get pause => 'Tạm dừng';

  @override
  String get play => 'Phát';

  @override
  String get exitFullscreen => 'Thu nhỏ';

  @override
  String get fullscreen => 'Toàn màn hình';

  @override
  String get slowMotion => 'Phát chậm';

  @override
  String get videoError =>
      'Không tải được video. Hãy kiểm tra kết nối mạng rồi thử lại.';

  @override
  String get videoMissing => 'Từ này chưa có video';

  @override
  String get variantMain => 'Chính';

  @override
  String get variantNorth => 'Miền Bắc';

  @override
  String get variantCentral => 'Miền Trung';

  @override
  String get variantSouth => 'Miền Nam';

  @override
  String get onboardingSkip => 'Bỏ qua';

  @override
  String get onboardingNext => 'Tiếp tục';

  @override
  String get onboardingStart => 'Bắt đầu';

  @override
  String get languageTitle => 'Chọn ngôn ngữ';

  @override
  String get languageSubtitle =>
      'Bạn có thể đổi lại bất cứ lúc nào trong Cài đặt.';

  @override
  String get regionStepTitle => 'Chọn vùng ký hiệu';

  @override
  String get regionStepSubtitle =>
      'Video sẽ ưu tiên ký hiệu của vùng này. Bạn có thể đổi lại trong Cài đặt.';

  @override
  String get introWelcomeTitle => 'Chào mừng đến với VSL Dictionary';

  @override
  String get introWelcomeBody =>
      'Từ điển Ký hiệu Việt Nam — tra cứu nhanh hơn 4300 từ ký hiệu, phân theo vùng miền (Bắc / Trung / Nam).';

  @override
  String get introOfflineTitle => 'Dùng offline hoàn toàn';

  @override
  String get introOfflineBody =>
      'Vào Cài đặt → “Tải toàn bộ từ điển” (~513 MB) để tải mọi video về máy. Sau đó tắt “Kiểm tra cập nhật khi mở ứng dụng” — khi đó app không cần mạng nữa.';

  @override
  String get introOfflineBodyFull =>
      'Mọi video đã có sẵn trong ứng dụng — không cần tải thêm, không cần mạng.';

  @override
  String get introWebTitle => 'Xem video trực tuyến';

  @override
  String get introWebBody =>
      'Bản web phát video trực tuyến nên cần có mạng. Để tra cứu khi không có mạng, hãy cài ứng dụng Android hoặc iOS.';

  @override
  String get introSourceTitle => 'Nguồn dữ liệu';

  @override
  String get introSourceBody =>
      'Dữ liệu từ dự án “NgonTay” — bản số hóa của Từ điển Ký hiệu Việt Nam (qipedc.moet.gov.vn, Trung tâm Ký hiệu Việt Nam / Bộ Giáo dục và Đào tạo). Ứng dụng dùng làm cá nhân, không phải tác phẩm gốc. Chúc học tốt!';

  @override
  String get notifChannelName => 'Tải video';

  @override
  String get notifRunningTitle => 'Đang tải video';

  @override
  String get notifCompleteTitle => 'Đã tải xong';

  @override
  String notifCompleteBody(int count) {
    return 'Đã tải $count video về máy';
  }

  @override
  String get notifErrorTitle => 'Một số video chưa tải được';

  @override
  String notifErrorBody(int failed, int total) {
    return '$failed/$total video tải không thành công';
  }

  @override
  String appVersion(String version, String build) {
    return 'Phiên bản $version ($build)';
  }

  @override
  String get backgroundStallHint =>
      'Tải xuống có vẻ bị dừng khi ứng dụng chạy nền. Nếu bạn dùng ứng dụng tường lửa/VPN (như Rethink DNS), hãy cho phép ứng dụng này dùng mạng khi chạy nền.';
}
