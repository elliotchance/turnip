module main

import encoding.utf8
import os

// CueTrack is a track of a cue sheet.
struct CueTrack {
mut:
	number int
	// artist is the PERFORMER of the track.
	artist string
	title  string
	// start is where the track starts in the audio file, in seconds.
	start f64
}

// track_lengths returns the length of each track in seconds, which is up to the
// start of the next track, or the end of the audio file for the last one.
fn track_lengths(starts []f64, duration f64) []f64 {
	mut lengths := []f64{}
	for i, start in starts {
		end := if i + 1 < starts.len { starts[i + 1] } else { duration }
		// A cue sheet can be wrong, such as going past the end of the file.
		lengths << if end > start { end - start } else { 0 }
	}

	return lengths
}

// CueFile is an audio file of a cue sheet and the tracks that are in it. A cue
// sheet of a mix has one.
struct CueFile {
mut:
	// name is as it's written in the cue sheet, which is relative to it.
	name   string
	tracks []CueTrack
}

// read_cue reads the audio files and their tracks from a cue sheet.
fn read_cue(path string) ![]CueFile {
	return parse_cue(os.read_file(path)!)
}

fn parse_cue(content string) ![]CueFile {
	mut text := content
	if text.starts_with('\xef\xbb\xbf') {
		text = text[3..]
	}
	if !utf8.validate_str(text) {
		// Older cue sheets are often ISO-8859-1.
		text = text.bytes().map(rune(it)).string()
	}

	mut files := []CueFile{}
	mut in_track := false
	// The INDEX 00 of a track is the gap before it, so it's only the start when
	// there is no INDEX 01.
	mut has_index_01 := false
	for line_number, raw_line in text.split_into_lines() {
		line := raw_line.trim_space()
		command := line.all_before(' ').to_upper()
		rest := line.all_after(' ').trim_space()
		match command {
			'FILE' {
				files << CueFile{
					name: cue_string(rest)
				}
				in_track = false
			}
			'TRACK' {
				if files.len == 0 {
					return error('line ${line_number + 1}: TRACK before FILE')
				}
				files[files.len - 1].tracks << CueTrack{
					number: rest.all_before(' ').int()
				}
				in_track = true
				has_index_01 = false
			}
			'TITLE', 'PERFORMER', 'INDEX' {
				// Before the first track these describe the whole cue sheet.
				if !in_track {
					continue
				}
				mut track := &files[files.len - 1].tracks[files[files.len - 1].tracks.len - 1]
				if command == 'TITLE' {
					track.title = cue_string(rest)
				} else if command == 'PERFORMER' {
					track.artist = cue_string(rest)
				} else {
					index := rest.all_before(' ').int()
					if index > 1 || has_index_01 {
						continue
					}
					track.start = cue_time(rest.all_after(' ').trim_space()) or {
						return error('line ${line_number + 1}: ${err}')
					}
					has_index_01 = index == 1
				}
			}
			else {}
		}
	}

	return files
}

// cue_string is the first value of a line, which can be in double quotes.
fn cue_string(s string) string {
	if s.starts_with('"') {
		return s[1..].all_before('"')
	}

	return s.all_before(' ')
}

// cue_time is the seconds of MM:SS:FF, where there are 75 frames in a second
// and the minutes are not limited to 59.
fn cue_time(s string) !f64 {
	parts := s.split(':')
	if parts.len != 3 || !parts.all(all_digits(it)) {
		return error('"${s}" is not a time, expected MM:SS:FF')
	}

	return f64(parts[0].int() * 60 + parts[1].int()) + f64(parts[2].int()) / 75
}
