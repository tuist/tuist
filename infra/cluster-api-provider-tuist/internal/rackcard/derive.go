// Package rackcard derives the passwords of a rack power device's management
// card from one root key. A cluster rebuilt from nothing computes the same
// passwords from the same key, so it logs in to the cards it adopted before
// without anyone at the rack.
//
// A password is
//
//	"Rc7-" + base62(HMAC-SHA256(rootKey, "tuist-rack-card/v1|" + site + "|" + identity + "|" + role))
//
// where base62 is the digest read as a big-endian unsigned integer and written
// as its 20 least significant base-62 digits, least significant first, over
// 0-9A-Za-z. The fixed prefix holds an upper case letter, a lower case letter,
// a digit and a special character, so every password meets the card's
// default policy whatever the digest is.
package rackcard

import (
	"crypto/hmac"
	"crypto/sha256"
	"fmt"
	"math/big"
	"strings"
)

// Role is which of a card's passwords is derived.
type Role string

const (
	// RoleAdmin is the card's administrator, admin.
	RoleAdmin Role = "admin"
	// RoleController is the controller's own account, tuist-controller.
	RoleController Role = "controller"
	// RoleControllerInitial is the password the controller's account is made
	// with, which the card makes it change at its first login.
	RoleControllerInitial Role = "controller-initial"
	// RoleBMCAdmin is a rack server BMC's admin account, the one the
	// operator logs in with.
	RoleBMCAdmin Role = "bmc-admin"
	// RoleBMCAdministrator is the BMC's second factory account,
	// Administrator.
	RoleBMCAdministrator Role = "bmc-administrator"
)

const (
	domain   = "tuist-rack-card/v1"
	prefix   = "Rc7-"
	alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
	digits   = 20
	// bmcDigits keeps a BMC password within the 20 characters an AMI
	// MegaRAC BMC takes.
	bmcDigits = 16

	// Length is every derived card password's length.
	Length = len(prefix) + digits
	// BMCLength is every derived BMC password's length.
	BMCLength = len(prefix) + bmcDigits
	// MinRootKeyLength is the shortest root key taken, in bytes.
	MinRootKeyLength = 16
)

// Passwords are one card's derived passwords.
type Passwords struct {
	Admin             string
	Controller        string
	ControllerInitial string
}

// ParseRootKey is the root key as stored, without a trailing newline.
func ParseRootKey(raw []byte) ([]byte, error) {
	key := []byte(strings.TrimRight(string(raw), "\r\n"))
	if len(key) < MinRootKeyLength {
		return nil, fmt.Errorf("the root key is %d bytes, shorter than %d", len(key), MinRootKeyLength)
	}
	return key, nil
}

// Identity is what a card's passwords are derived for: its management MAC in
// lower case when recorded, otherwise "name:" and its object's name.
func Identity(mac, name string) string {
	if mac != "" {
		return strings.ToLower(mac)
	}
	return "name:" + name
}

// Password derives one of a card's passwords.
func Password(rootKey []byte, site, identity string, role Role) string {
	return derive(rootKey, site, identity, role, digits)
}

// BMCPassword derives one of a rack server BMC's passwords, a role of
// RoleBMCAdmin or RoleBMCAdministrator, its identity the BMC's MAC: the same
// derivation with 16 digits, BMCLength characters.
func BMCPassword(rootKey []byte, site, identity string, role Role) string {
	return derive(rootKey, site, identity, role, bmcDigits)
}

func derive(rootKey []byte, site, identity string, role Role, digits int) string {
	mac := hmac.New(sha256.New, rootKey)
	mac.Write([]byte(domain + "|" + site + "|" + identity + "|" + string(role)))
	n := new(big.Int).SetBytes(mac.Sum(nil))
	base, digit := big.NewInt(int64(len(alphabet))), new(big.Int)
	out := make([]byte, 0, len(prefix)+digits)
	out = append(out, prefix...)
	for range digits {
		n.DivMod(n, base, digit)
		out = append(out, alphabet[digit.Int64()])
	}
	return string(out)
}

// Derive derives every password of a card.
func Derive(rootKey []byte, site, identity string) Passwords {
	return Passwords{
		Admin:             Password(rootKey, site, identity, RoleAdmin),
		Controller:        Password(rootKey, site, identity, RoleController),
		ControllerInitial: Password(rootKey, site, identity, RoleControllerInitial),
	}
}
