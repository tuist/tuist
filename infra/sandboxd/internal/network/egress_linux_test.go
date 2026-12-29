//go:build linux

package network

import (
	"encoding/binary"
	"testing"
)

// nflogMessage is an NFULNL_MSG_PACKET body: its nfgenmsg, then a prefix
// and a payload attribute, each padded to 4 bytes.
func nflogMessage(prefix string, payload []byte) []byte {
	msg := []byte{2, 0, 0, EgressLogGroup}
	attr := func(kind uint16, value []byte) {
		msg = binary.NativeEndian.AppendUint16(msg, uint16(4+len(value)))
		msg = binary.NativeEndian.AppendUint16(msg, kind)
		msg = append(msg, value...)
		for len(msg)%4 != 0 {
			msg = append(msg, 0)
		}
	}
	attr(nfulaPrefix, append([]byte(prefix), 0))
	attr(nfulaPayload, payload)
	return msg
}

func TestParseNFLOGReadsTheVerdictAndDestination(t *testing.T) {
	// An IPv4 header with options (24 bytes), then TCP to port 443.
	tcp := make([]byte, 28)
	tcp[0] = 0x46
	tcp[9] = 6
	copy(tcp[16:20], []byte{203, 0, 113, 7})
	binary.BigEndian.PutUint16(tcp[24+2:], 443)
	verdict, rec, dst, ok := parseNFLOG(nflogMessage("denied", tcp))
	if !ok || verdict != "denied" || dst.String() != "203.0.113.7" || rec.Protocol != "tcp" || rec.Port != 443 || rec.Kind != "connection" {
		t.Fatalf("parsed %v %+v %v %v", verdict, rec, dst, ok)
	}

	icmp := make([]byte, 20)
	icmp[0] = 0x45
	icmp[9] = 1
	copy(icmp[16:20], []byte{198, 51, 100, 1})
	if _, rec, _, ok := parseNFLOG(nflogMessage("observed", icmp)); !ok || rec.Protocol != "icmp" || rec.Port != 0 {
		t.Fatalf("icmp parsed %+v %v", rec, ok)
	}
	if _, _, _, ok := parseNFLOG(nflogMessage("something-else", tcp)); ok {
		t.Fatal("parsed a packet another rule logged")
	}
	if _, _, _, ok := parseNFLOG(nflogMessage("allowed", tcp[:12])); ok {
		t.Fatal("parsed a truncated packet")
	}
}
