module main

import math
import os
import time

// A command that takes a while prints how far it is to stderr as a line, such
// as:
//
//   Updating [██████░░░░░░░░░░░░░░░░░░] 3/15 20% 0:12 left
//
// In a terminal it's one line that changes (each starts with "\r"), and
// otherwise it's a line for each. The app runs the same command and decodes
// the lines (see decode_progress) to show its own progress bar.

// progress_width is how many characters the bar is.
const progress_width = 24

const progress_done = '█'
const progress_left = '░'

// Progress prints how far a command is, such as how many mixes are done (see
// SetOptions.progress).
struct Progress {
	// label is what is happening, such as "Updating".
	label   string
	started time.Time = time.now()
mut:
	// open is when the line in a terminal doesn't have its end yet.
	open bool
}

fn (mut p Progress) print(done int, total int) {
	line := progress_line(p.label, done, total, time.since(p.started))
	if os.is_atty(2) != 1 {
		eprintln(line)
		return
	}
	// What is after it from a longer line before it is cleared.
	eprint('\r${line}\x1b[K')
	p.open = done < total
	if !p.open {
		eprintln('')
	}
}

// end ends the line in a terminal, so that what is printed after it (such as
// what went wrong) is on its own line.
fn (mut p Progress) end() {
	if p.open {
		eprintln('')
		p.open = false
	}
}

// progress_line is the line of progress when done of the total are done after
// a time: the label, a bar, how many and the percent of them, and how long the
// rest will take (from how long they took so far), or how long it took when
// they are all done.
fn progress_line(label string, done int, total int, took time.Duration) string {
	fraction := if total > 0 { f64(done) / total } else { 1.0 }
	filled := int(math.round(fraction * progress_width))
	bar := progress_done.repeat(filled) + progress_left.repeat(progress_width - filled)
	mut line := '${label} [${bar}] ${done}/${total} ${int(fraction * 100)}%'
	if done >= total {
		line += ' ${short_duration(took)}'
	} else if done > 0 {
		line += ' ${short_duration(took * (total - done) / done)} left'
	}

	return line
}

// short_duration is a time as minutes and seconds (such as 1:05), with hours
// when it has them (such as 1:02:05).
fn short_duration(d time.Duration) string {
	seconds := int(d.seconds())
	if seconds >= 3600 {
		return '${seconds / 3600}:${(seconds / 60 % 60):02}:${(seconds % 60):02}'
	}

	return '${seconds / 60}:${(seconds % 60):02}'
}

// ProgressLine is a line of progress (see progress_line), decoded.
struct ProgressLine {
	label string
	done  int
	total int
	// time is how long the rest will take (such as "0:12 left") or how long
	// it took, which a line doesn't have before the first is done.
	time string
}

// text is the progress as words, such as "Updating 3 of 15, 0:12 left".
fn (p ProgressLine) text() string {
	return '${p.label} ${p.done} of ${p.total}${if p.time == '' { '' } else { ', ${p.time}' }}'
}

// decode_progress is a line of progress (see progress_line) decoded, or none
// when the line isn't one.
fn decode_progress(line string) ?ProgressLine {
	label := line.all_before(' [')
	if label == line || label == '' {
		return none
	}
	rest := line.all_after(' [')
	bar := rest.all_before('] ')
	if bar == rest || bar.runes().any(it.str() !in [progress_done, progress_left]) {
		return none
	}
	fields := rest.all_after('] ').split(' ')
	if fields.len < 2 || !fields[0].contains('/') || !fields[1].ends_with('%') {
		return none
	}
	done := fields[0].all_before('/')
	total := fields[0].all_after('/')
	if !done.is_int() || !total.is_int() {
		return none
	}

	return ProgressLine{
		label: label
		done:  done.int()
		total: total.int()
		time:  fields[2..].join(' ')
	}
}
