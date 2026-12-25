module main

import x.json2
import os

// AudioFile is everything we read from a single audio file. A tag that the file
// doesn't have is an empty string.
struct AudioFile {
mut:
	path          string
	title         string
	artist        string
	album         string
	album_artist  string
	composer      string
	genre         string
	grouping      string
	date          string
	track         string
	track_total   string
	disc          string
	disc_total    string
	comment       string
	format        string
	duration      f64
	bit_rate      int
	sample_rate   int
	channels      int
	size          i64
	modified_time i64
	// The cover art as it is in the file, which is empty and 0 without any.
	// cover_size is in bytes.
	cover_format string
	cover_size   int
	cover_width  int
	cover_height int
}

struct ProbeOutput {
	format  ProbeFormat
	streams []ProbeStream
}

struct ProbeFormat {
	duration string
	bit_rate string
	tags     map[string]string
}

struct ProbeStream {
	codec_type  string
	codec_name  string
	sample_rate string
	channels    int
	width       int
	height      int
	tags        map[string]string
}

// probe_json is the JSON of what ffprobe outputs, without the warnings that
// come before it (such as "No JPEG data found in image" for a broken picture),
// which are in the same output.
fn probe_json(output string) string {
	if output.starts_with('{') {
		return output
	}
	at := output.index('\n{') or { return output }

	return output[at + 1..]
}

// probe reads the tags and audio properties of a file with ffprobe.
fn probe(path string) !AudioFile {
	result := os.exec(['ffprobe', '-v', 'error', '-show_format', '-show_streams', '-of', 'json',
		path])
	if result.exit_code != 0 {
		// The output also has an empty JSON object after the message.
		return error(result.output.all_before_last('{').trim_space().replace('\n', ': '))
	}

	out := json2.decode[ProbeOutput](probe_json(result.output))!

	// Some containers (such as Ogg) keep the tags on the stream rather than the
	// file, and the case of the names depends on the format.
	mut tags := map[string]string{}
	mut file := AudioFile{
		path: path
	}
	mut found_audio := false
	for stream in out.streams {
		// The cover art is a video stream of one frame.
		if stream.codec_type == 'video' && file.cover_format == '' {
			file.cover_format = cover_art_format(stream.codec_name)
			file.cover_width = stream.width
			file.cover_height = stream.height
		}
		if stream.codec_type != 'audio' || found_audio {
			continue
		}
		found_audio = true
		file.format = stream.codec_name
		file.sample_rate = stream.sample_rate.int()
		file.channels = stream.channels
		for k, v in stream.tags {
			tags[k.to_lower()] = v
		}
	}
	if !found_audio {
		return error('no audio stream')
	}
	// The cover art of the tag, which turnip reads itself (see tag_picture),
	// is the one that the format and size are of. ffmpeg can find another
	// picture first (such as the chapter images of an M4A).
	if picture := tag_picture(path) {
		if mime := image_mime_type(picture) {
			file.cover_format = if mime == 'image/png' { 'png' } else { 'jpeg' }
			file.cover_width, file.cover_height = image_dimensions(picture)
		}
	}
	for k, v in out.format.tags {
		tags[k.to_lower()] = v
	}

	file.title = tags['title']
	file.artist = tags['artist']
	file.album = tags['album']
	file.album_artist = first_tag(tags, ['album_artist', 'albumartist', 'album artist'])
	file.composer = tags['composer']
	file.genre = probe_genre(path, tags['genre'])
	// The grouping in ID3 is TIT1 (which ffprobe calls "grouping"), but iTunes and
	// Apple Music use that for the work and put the grouping in GRP1 instead,
	// which ffprobe doesn't report.
	id3 := id3_text_frames(path)
	file.grouping = first_tag({
		'grp1':     first_tag(id3, ['GRP1', 'GP1'])
		'grouping': first_tag(tags, ['grouping', 'tit1', 'contentgroup'])
	}, ['grp1', 'grouping'])
	file.date = first_tag(tags, ['date', 'year', 'originaldate'])
	// The number of the track and how many there are is one tag in most formats
	// ("5/12"), and so is the disc. Some have a tag of their own for how many.
	file.track, file.track_total = split_number_total(first_tag(tags, ['track', 'tracknumber']))
	if file.track_total == '' {
		file.track_total = first_tag(tags, ['tracktotal', 'totaltracks'])
	}
	file.disc, file.disc_total = split_number_total(first_tag(tags, ['disc', 'discnumber']))
	if file.disc_total == '' {
		file.disc_total = first_tag(tags, ['disctotal', 'totaldiscs'])
	}
	file.comment = first_tag(tags, ['comment', 'description'])
	file.duration = out.format.duration.f64()
	file.bit_rate = out.format.bit_rate.int()

	return file
}

// probe_genre is the genres of a file (see join_genres), where ffprobe found
// the genre tag. A tag can have several values, which are each a genre. ffprobe
// only reports the first of those of an ID3v2 tag or an MP4, which are read
// from the tag instead, and joins those of a Vorbis comment (such as of a FLAC)
// with semicolons. Each value can also be several genres between commas (see
// split_genres). A single value is as ffprobe has it, which is also how an
// ID3 genre number (such as "(31)") becomes its name.
fn probe_genre(path string, tag string) string {
	mut values := if is_mp4(path) {
		mp4_text_values(path, mp4_text_items['genre'])
	} else {
		id3_text_values(path, ['TCON', 'TCO'])
	}
	if values.len < 2 {
		values = if os.file_ext(path).to_lower() in vorbis_extensions {
			tag.split(';')
		} else {
			[tag]
		}
	}

	return join_genres(values)
}

// vorbis_extensions are the files that have their tags in Vorbis comments, a
// tag of which can be there several times.
const vorbis_extensions = ['.flac', '.ogg', '.oga', '.opus']

// split_number_total is the number and the total of a tag such as "5/12". It
// has no total if the tag is only a number.
fn split_number_total(tag string) (string, string) {
	if !tag.contains('/') {
		return tag.trim_space(), ''
	}

	return tag.all_before('/').trim_space(), tag.all_after('/').trim_space()
}

fn first_tag(tags map[string]string, names []string) string {
	for name in names {
		if tags[name] != '' {
			return tags[name]
		}
	}

	return ''
}

// cover_art_format is the format of cover art from the codec that ffprobe says
// it has, such as "jpeg" for "mjpeg".
fn cover_art_format(codec string) string {
	return if codec == 'mjpeg' { 'jpeg' } else { codec }
}
