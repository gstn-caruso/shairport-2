/*
 * Layout-sensitive FFmpeg accessors. Build against the headers accompanying
 * the runtime libraries; allocation, decoding and conversion stay in Ruby.
 */
#include <libavcodec/avcodec.h>
#include <libavutil/frame.h>
#include <libswresample/swresample.h>

int shairport_ffmpeg_abi_matches(void) {
  return (avcodec_version() >> 16) == LIBAVCODEC_VERSION_MAJOR &&
         (avutil_version() >> 16) == LIBAVUTIL_VERSION_MAJOR &&
         (swresample_version() >> 16) == LIBSWRESAMPLE_VERSION_MAJOR;
}

int shairport_ffmpeg_padding_size(void) {
  return AV_INPUT_BUFFER_PADDING_SIZE;
}

void shairport_codec_set_extradata(AVCodecContext *context, uint8_t *data, int size) {
  context->extradata = data;
  context->extradata_size = size;
}

void shairport_codec_set_sample_rate(AVCodecContext *context, int rate) {
  context->sample_rate = rate;
}

int shairport_codec_sample_format(const AVCodecContext *context) {
  return context->sample_fmt;
}

int shairport_frame_samples(const AVFrame *frame) {
  return frame->nb_samples;
}

int shairport_frame_format(const AVFrame *frame) {
  return frame->format;
}

int shairport_frame_sample_rate(const AVFrame *frame) {
  return frame->sample_rate;
}

int shairport_frame_channels(const AVFrame *frame) {
  return frame->ch_layout.nb_channels;
}

const uint8_t *shairport_frame_plane(const AVFrame *frame, int plane) {
  return frame->extended_data ? frame->extended_data[plane] : NULL;
}

size_t shairport_channel_layout_size(void) {
  return sizeof(AVChannelLayout);
}

int shairport_channel_layout_channels(const AVChannelLayout *layout) {
  return layout->nb_channels;
}

const enum AVSampleFormat *shairport_codec_sample_formats(const AVCodec *codec) {
#if LIBAVCODEC_VERSION_INT >= AV_VERSION_INT(61, 13, 100)
  const enum AVSampleFormat *formats = NULL;
  int count = 0;
  if (avcodec_get_supported_config(NULL, codec, AV_CODEC_CONFIG_SAMPLE_FORMAT, 0,
                                   (const void **)&formats, &count) < 0 || count <= 0)
    return NULL;
  return formats;
#else
  return codec->sample_fmts;
#endif
}
