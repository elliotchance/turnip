module main

import x.json2
import os

// AudioFile is everything we read from a single audio file. A tag that the file
// doesn't have is an empty string.
struct AudioFile {
mut:
	path         string
	title        string
	artist       string
	album        string
	album_artist string
	composer     string
	genre        string
	grouping     string
	date         string
	track        string
	track_total  string
	disc         string
	disc_total   string
	comment      string
	format       string
	duration     f64
	bit_rate     int
	sample_rate  int
	channels     int
	size         i64
	modified_at  i64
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
	tags        map[string]string
}

// probe reads the tags and audio properties of a file with ffprobe.
fn probe(path string) !AudioFile {
	result := os.exec(['ffprobe', '-v', 'error', '-show_format', '-show_streams', '-of', 'json',
		path])
	if result.exit_code != 0 {
		// The output also has an empty JSON object after the message.
		return error(result.output.all_before_last('{').trim_space().replace('\n', ': '))
	}

	out := json2.decode[ProbeOutput](result.output)!

	// Some containers (such as Ogg) keep the tags on the stream rather than the
	// file, and the case of the names depends on the format.
	mut tags := map[string]string{}
	mut file := AudioFile{
		path: path
	}
	mut found_audio := false
	for stream in out.streams {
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
	for k, v in out.format.tags {
		tags[k.to_lower()] = v
	}

	file.title = tags['title']
	file.artist = tags['artist']
	file.album = tags['album']
	file.album_artist = first_tag(tags, ['album_artist', 'albumartist', 'album artist'])
	file.composer = tags['composer']
	file.genre = tags['genre']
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
