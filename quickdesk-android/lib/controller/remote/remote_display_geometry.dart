import '../../protocol/proto/protobuf_messages.dart';

typedef RemoteDisplayGeometry = ({
  int width,
  int height,
  int originX,
  int originY,
});

RemoteDisplayGeometry? resolveRemoteDisplayGeometry(
  List<VideoTrackLayout> tracks, {
  required String? renderedStreamId,
  required Iterable<String> videoStreamIds,
}) {
  if (renderedStreamId == null || !videoStreamIds.contains(renderedStreamId)) {
    return null;
  }

  // Chromium can advertise unnamed capture layouts beside its real streams.
  // An unnamed layout identifies this renderer only for a single-video session.
  final matching =
      tracks.where((track) => track.mediaStreamId == renderedStreamId).toList();
  if (matching.isEmpty &&
      tracks.length == 1 &&
      (tracks.single.mediaStreamId ?? '').isEmpty &&
      videoStreamIds.length == 1) {
    matching.add(tracks.single);
  }
  if (matching.length != 1) return null;

  final track = matching.single;
  final width = track.width ?? 0;
  final height = track.height ?? 0;
  if (width <= 0 || height <= 0) return null;
  return (
    width: width,
    height: height,
    originX: track.positionX ?? 0,
    originY: track.positionY ?? 0,
  );
}
