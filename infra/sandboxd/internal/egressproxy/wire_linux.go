package egressproxy

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"

	"golang.org/x/sys/unix"
)

// maxMessage bounds a control message. A drain's records are the largest.
const maxMessage = 16 << 20

// writeMessage sends v after its length, with file's descriptor if any.
func writeMessage(conn *net.UnixConn, v any, file *os.File) error {
	body, err := json.Marshal(v)
	if err != nil {
		return err
	}
	var oob []byte
	if file != nil {
		oob = unix.UnixRights(int(file.Fd()))
	}
	header := binary.BigEndian.AppendUint32(nil, uint32(len(body))) //nolint:gosec // Bounded by the reader.
	if _, _, err := conn.WriteMsgUnix(header, oob, nil); err != nil {
		return err
	}
	_, err = conn.Write(body)
	return err
}

// readMessage reads one message into v and returns the descriptor it
// carried, if any.
func readMessage(conn *net.UnixConn, v any) (*os.File, error) {
	header := make([]byte, 4)
	oob := make([]byte, unix.CmsgSpace(4*4))
	n, oobn, _, _, err := conn.ReadMsgUnix(header, oob)
	if err != nil {
		return nil, err
	}
	if n == 0 {
		return nil, io.EOF
	}
	file, err := descriptor(oob[:oobn])
	if err != nil {
		return nil, err
	}
	fail := func(err error) (*os.File, error) {
		if file != nil {
			_ = file.Close()
		}
		return nil, err
	}
	if _, err := io.ReadFull(conn, header[n:]); err != nil {
		return fail(err)
	}
	size := binary.BigEndian.Uint32(header)
	if size > maxMessage {
		return fail(fmt.Errorf("a %d byte message", size))
	}
	body := make([]byte, size)
	if _, err := io.ReadFull(conn, body); err != nil {
		return fail(err)
	}
	if err := json.Unmarshal(body, v); err != nil {
		return fail(err)
	}
	return file, nil
}

func descriptor(oob []byte) (*os.File, error) {
	if len(oob) == 0 {
		return nil, nil
	}
	messages, err := unix.ParseSocketControlMessage(oob)
	if err != nil {
		return nil, err
	}
	var file *os.File
	for _, message := range messages {
		fds, err := unix.ParseUnixRights(&message)
		if err != nil {
			continue
		}
		for _, fd := range fds {
			if file == nil {
				file = os.NewFile(uintptr(fd), "netns")
			} else {
				_ = unix.Close(fd)
			}
		}
	}
	if file == nil {
		return nil, errors.New("no descriptor in the control message")
	}
	return file, nil
}
