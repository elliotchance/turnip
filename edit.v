module main

import os
import time
import elliotchance.vsql.vsql

// The app changes a mix by running the same command that changes it from a
// shell (turnip mixes id:... -set-...), so that there is only one way that a
// mix is changed.

// EditField is a field of a mix that can be set in the app.
struct EditField {
	name  string
	label string
	// boolean is for a field that is true or false, rather than text.
	boolean bool
}

// mix_edit_fields are the fields of mix_set_fields as they are edited.
const mix_edit_fields = mix_set_fields.map(EditField{
	name:    it
	label:   it.replace('_', ' ').capitalize()
	boolean: it == 'love'
})

// edit_value is the value that a mix has for a field that can be set.
fn edit_value(mix Mix, field string) string {
	return if field == 'love' { mix.love.str() } else { mix.field(field) }
}

// mix_command is the arguments of turnip that set fields of a mix.
fn mix_command(db_path string, id string, sets []SetArg) []string {
	mut args := ['mixes']
	if db_path != default_db_path {
		args << ['--db', db_path]
	}
	args << 'id:${id}'
	for set in sets {
		args << '-set-${set.field}=${set.value}'
	}

	return args
}

// shown_command is the command as it's typed in a shell.
fn shown_command(args []string) string {
	mut words := ['turnip']
	for arg in args {
		// The value of a field is what has the quotes, not the whole argument.
		words << if arg.starts_with('-set-') && arg.contains('=') {
			'${arg.all_before('=')}=${shell_quote(arg.all_after('='))}'
		} else {
			shell_quote(arg)
		}
	}

	return words.join(' ')
}

// shell_quote is a word of a command, in single quotes if it has anything that
// a shell would not take as it is. The script of the edit page does the same.
fn shell_quote(word string) string {
	if word != '' && word.bytes().all(it.is_alnum() || it in '_@%+=:,./-'.bytes()) {
		return word
	}

	return "'" + word.replace("'", "'\\''") + "'"
}

// run_turnip runs this turnip with arguments, and returns what it printed. It's
// an error with what it printed if it failed.
fn run_turnip(args []string) !string {
	mut command := [os.executable()]
	command << args
	result := os.exec(command)
	if result.exit_code != 0 {
		return error(result.output.trim_space())
	}

	return result.output
}

// MixDetail is something about a mix that is shown where it's edited, for
// reference: it can't be changed there.
struct MixDetail {
	label string
	value string
}

// mix_details is what there is to know about a mix and its file that can't be
// set, such as where the file is and how large it is. What the file doesn't
// have is left out.
fn mix_details(db_path string, mix Mix) ![]MixDetail {
	mut details := [MixDetail{'ID', mix.id}, MixDetail{'Path', mix.path}]

	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut find := db.prepare('SELECT size, duration, format, bit_rate, sample_rate, channels,
		modified_at, cue_path FROM files WHERE id = ?')!
	for row in find.query({
		'?1': vsql.new_varchar_value(mix.id)
	})! {
		size := row.get('SIZE')!
		if !size.is_null {
			details << MixDetail{'Size', '${format_size(size.int_value())} (${size.int_value()} bytes)'}
		}
		details << MixDetail{'Duration', format_seconds(row.get_f64('DURATION')!)}
		format := row.get('FORMAT')!
		if !format.is_null {
			details << MixDetail{'Format', format.string_value()}
		}
		bit_rate := row.get('BIT_RATE')!
		if !bit_rate.is_null && bit_rate.int_value() > 0 {
			details << MixDetail{'Bit rate', '${bit_rate.int_value() / 1000} kb/s'}
		}
		sample_rate := row.get('SAMPLE_RATE')!
		if !sample_rate.is_null && sample_rate.int_value() > 0 {
			details << MixDetail{'Sample rate', '${sample_rate.int_value()} Hz'}
		}
		channels := row.get('CHANNELS')!
		if !channels.is_null && channels.int_value() > 0 {
			details << MixDetail{'Channels', channels.int_value().str()}
		}
		modified := row.get('MODIFIED_AT')!
		if !modified.is_null {
			details << MixDetail{'Modified', time.unix(modified.int_value()).local().format_ss()}
		}
		cue := row.get('CUE_PATH')!
		if !cue.is_null {
			details << MixDetail{'Cue sheet', cue.string_value()}
		}
	}
	// The cover is as it's kept, which is smaller than the cover art of the
	// file can be.
	if mix.cover != '' {
		mut find_cover_stats := db.prepare('SELECT format, size, width, height FROM covers WHERE id = ?')!
		for row in find_cover_stats.query({
			'?1': vsql.new_varchar_value(mix.cover)
		})! {
			details << MixDetail{'Cover', '${row.get_int('WIDTH')!}x${row.get_int('HEIGHT')!} ${row.get_string('FORMAT')!}, ${format_size(row.get_int('SIZE')!)} (as kept by turnip)'}
		}
	}
	if mix.tracks != '' {
		details << MixDetail{'Tracks', mix.tracks}
	}
	if mix.listened != '' {
		details << MixDetail{'Last listened', mix.listened}
	}

	return details
}

// format_seconds is a duration as H:MM:SS.
fn format_seconds(seconds f64) string {
	total := int(seconds + 0.5)

	return '${total / 3600}:${(total / 60) % 60:02}:${total % 60:02}'
}
