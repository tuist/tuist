/// Size of the input prefix to append to the current staging window.
pub(super) fn take_bytes(buffered: usize, window: usize, input: usize) -> usize {
    let room = window - buffered;
    if input < room { input } else { room }
}
