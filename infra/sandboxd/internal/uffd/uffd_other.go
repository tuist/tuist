//go:build !linux

package uffd

import (
	"context"
	"errors"
	"time"
)

// Server needs userfaultfd, which only Linux has.
type Server struct{}

func Listen(path string) (*Server, error) {
	return nil, errors.New("userfaultfd needs linux")
}

func (s *Server) Close() error                 { return nil }
func (s *Server) Stats() Stats                 { return Stats{} }
func (s *Server) WorkingSet() []int            { return nil }
func (s *Server) Touched(int) bool             { return false }
func (s *Server) TouchedSince(time.Time) []int { return nil }
func (s *Server) TouchedCount() int            { return 0 }
func (s *Server) Serve(ctx context.Context, src Source, opts Options) error {
	return errors.New("userfaultfd needs linux")
}

// File is a Source reading a memory image on the node.
type File struct{}

func OpenFile(path string, chunkSize int64) (*File, error) {
	return nil, errors.New("userfaultfd needs linux")
}

func (f *File) Size() int64                                      { return 0 }
func (f *File) ChunkSize() int64                                 { return 0 }
func (f *File) Close() error                                     { return nil }
func (f *File) Chunk(ctx context.Context, i int) ([]byte, error) { return nil, nil }
