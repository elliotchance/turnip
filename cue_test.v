module main

fn test_parse_cue() {
	// The indentation, the trailing space and the CRLF are from real cue sheets.
	files := parse_cue('PERFORMER "Sophie Sugar"\nTITLE "2010-05-07 Symphony #10"\n' +
		'FILE "2010-05-07 Sophie Sugar - Symphony #10.mp3" MP3\n' +
		'  TRACK 01 AUDIO\n    PERFORMER "Symhony"\n    TITLE "Intro"\n    INDEX 01 00:00:00 \n' +
		' TRACK 02 AUDIO\r\n    PERFORMER "Yenn"\r\n    TITLE "Monzen (Stoneface & Terminal Remix)"\r\n    INDEX 01 00:12:00\r\n' +
		'TRACK 03 AUDIO\n    TITLE Untitled\n    INDEX 00 61:30:00\n    INDEX 01 61:35:15\n    INDEX 02 70:00:00\n' +
		'  TRACK 04 AUDIO\n    INDEX 00 99:59:74\n')!

	assert files.len == 1
	assert files[0].name == '2010-05-07 Sophie Sugar - Symphony #10.mp3'
	assert files[0].tracks == [
		CueTrack{
			number: 1
			artist: 'Symhony'
			title:  'Intro'
			start:  0
		},
		CueTrack{
			number: 2
			artist: 'Yenn'
			title:  'Monzen (Stoneface & Terminal Remix)'
			start:  12
		},
		CueTrack{
			number: 3
			title:  'Untitled'
			start:  61 * 60 + 35 + 15.0 / 75
		},
		CueTrack{
			number: 4
			start:  99 * 60 + 59 + 74.0 / 75
		},
	]
}

fn test_parse_cue_with_several_files() {
	files := parse_cue('\xef\xbb\xbfFILE one.wav WAVE\nTRACK 01 AUDIO\nINDEX 01 00:00:00\n' +
		'FILE "two.wav" WAVE\nTRACK 02 AUDIO\nTITLE "B"\nINDEX 01 00:00:00\nTRACK 03 AUDIO\nINDEX 01 01:00:00\n')!

	assert files.map(it.name) == ['one.wav', 'two.wav']
	assert files.map(it.tracks.map(it.number)) == [[1], [2, 3]]
	assert files[1].tracks[0].title == 'B'
}

fn test_parse_cue_as_iso_8859_1() {
	files := parse_cue('FILE "a.mp3" MP3\nTRACK 01 AUDIO\nTITLE "Caf\xe9"\nINDEX 01 00:00:00\n')!

	assert files[0].tracks[0].title == 'Café'
}

fn test_parse_cue_errors() {
	for content, expected in {
		'TRACK 01 AUDIO\n':                                 'line 1: TRACK before FILE'
		'FILE "a.mp3" MP3\nTRACK 01 AUDIO\nINDEX 01 1:2\n': 'line 3: "1:2" is not a time'
	} {
		if _ := parse_cue(content) {
			assert false, content
		} else {
			assert err.msg().contains(expected), err.msg()
		}
	}
}

fn test_track_lengths() {
	assert track_lengths([0.0, 12, 355.5], 600) == [12.0, 343.5, 244.5]
	assert track_lengths([0.0], 60.25) == [60.25]
	assert track_lengths([]f64{}, 60) == []
	// The cue sheet goes past the end of the file, and it's out of order.
	assert track_lengths([0.0, 700, 650], 600) == [700.0, 0, 0]
}
