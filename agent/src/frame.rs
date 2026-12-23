//! The wire format shared with vm.js on the page.
//!
//! `channel: u8, kind: u8, length: u16 (little endian), payload`
//!
//! Channel 0 is about the machine; every other channel is one window.

pub const HEADER: usize = 4;

// VM to page
pub const HELLO: u8 = 1; // 0: protocol version
pub const APPS: u8 = 2; // 0: one `id \t name \t comment \t minimum size` line per app
pub const EXIT: u8 = 3; // n: exit status, the window can go
pub const HALT: u8 = 4; // 0: someone ran `poweroff`
pub const TITLE: u8 = 5; // n: what's running in front, or empty for the shell's own prompt
pub const STATS: u8 = 6; // 0: `kernel \t uptime in s \t memory in kB \t available kB \t processes`
pub const ASK: u8 = 7; // 0: `verb \t argument \t ...`, something a program wants from the desktop

// page to VM
pub const OPEN: u8 = 10; // n: cols u16, rows u16, app id (empty for a shell)
pub const RESIZE: u8 = 11; // n: cols u16, rows u16
pub const CLOSE: u8 = 12; // n: the window was closed
pub const ASK_STATS: u8 = 13; // 0: please send STATS

// both ways
pub const DATA: u8 = 20;
// Always a running total as u32. From the page, channel n counts bytes it has drawn.
// From the VM:
// Channel 0 counts bytes taken off the wire: the emulator drops whatever arrives while
// the guest has no buffer free, so the page may only have a little in flight.
// Channel n counts bytes the program's terminal accepted.
pub const ACK: u8 = 21;

pub const VERSION: u8 = 1;

#[derive(Debug, PartialEq)]
pub struct Frame {
    pub channel: u8,
    pub kind: u8,
    pub payload: Vec<u8>,
}

pub fn encode(out: &mut Vec<u8>, channel: u8, kind: u8, payload: &[u8]) {
    let len = payload.len().min(u16::MAX as usize);
    out.extend_from_slice(&[channel, kind]);
    out.extend_from_slice(&(len as u16).to_le_bytes());
    out.extend_from_slice(&payload[..len]);
}

/// Reassembles frames from reads of any size.
#[derive(Default)]
pub struct Decoder {
    buf: Vec<u8>,
}

impl Decoder {
    pub fn push(&mut self, bytes: &[u8]) {
        self.buf.extend_from_slice(bytes);
    }

    pub fn next(&mut self) -> Option<Frame> {
        if self.buf.len() < HEADER {
            return None;
        }
        let end = HEADER + u16::from_le_bytes([self.buf[2], self.buf[3]]) as usize;
        if self.buf.len() < end {
            return None;
        }
        let frame = Frame {
            channel: self.buf[0],
            kind: self.buf[1],
            payload: self.buf[HEADER..end].to_vec(),
        };
        self.buf.drain(..end);
        Some(frame)
    }
}

/// `cols, rows` from the front of an OPEN or RESIZE payload.
pub fn size(payload: &[u8]) -> Option<(u16, u16)> {
    let b: &[u8; 4] = payload.get(..4)?.try_into().ok()?;
    let (cols, rows) = (u16::from_le_bytes([b[0], b[1]]), u16::from_le_bytes([b[2], b[3]]));
    (cols > 0 && rows > 0).then_some((cols, rows))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn survives_being_split_anywhere() {
        let mut wire = Vec::new();
        encode(&mut wire, 1, DATA, b"ls\r");
        encode(&mut wire, 0, HELLO, &[]);
        encode(&mut wire, 255, DATA, &[7; 3000]);
        for step in [1, 2, 3, 5, 4096] {
            let (mut d, mut got) = (Decoder::default(), Vec::new());
            for part in wire.chunks(step) {
                d.push(part);
                while let Some(f) = d.next() {
                    got.push(f);
                }
            }
            assert_eq!(got.len(), 3, "step {step}");
            assert_eq!(got[0], Frame { channel: 1, kind: DATA, payload: b"ls\r".to_vec() });
            assert_eq!(got[2].payload.len(), 3000);
        }
    }

    #[test]
    fn waits_for_the_rest() {
        let mut d = Decoder::default();
        d.push(&[1, DATA, 5, 0, b'h', b'i']);
        assert_eq!(d.next(), None);
        d.push(b"ya!");
        assert_eq!(d.next().unwrap().payload, b"hiya!");
        assert_eq!(d.next(), None);
    }

    #[test]
    fn rejects_bad_sizes() {
        assert_eq!(size(&[80, 0, 24, 0, b'v']), Some((80, 24)));
        assert_eq!(size(&[80, 0, 24]), None);
        assert_eq!(size(&[0, 0, 24, 0]), None);
    }
}
