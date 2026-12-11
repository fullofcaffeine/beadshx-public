package readonlyfacade

import (
	"context"
	"errors"

	"github.com/steveyegge/beads/internal/storage/uow"
	"github.com/steveyegge/beads/internal/types"
)

func staleFilter(days int, status string, limit int) types.StaleFilter {
	return types.StaleFilter{Days: days, Status: status, Limit: limit}
}

func projectStalePage(items []*types.Issue) (*IssueListPage, error) {
	projected := make([]IssueListItem, 0, len(items))
	for _, item := range items {
		if item == nil {
			return nil, errors.New("stale query returned a nil issue")
		}
		projected = append(projected, IssueListItem{IssueRecord: projectIssueRecord(*item)})
	}
	return &IssueListPage{items: projected}, nil
}

// ReadStaleOutcome runs one proxied stale query in a fresh read transaction.
func (s *QuerySession) ReadStaleOutcome(days int, status string, limit int) *IssueListOutcome {
	if _, _, err := s.activeReader(); err != nil {
		return issueListOutcome(nil, err)
	}
	page, err := uow.RunTxRead(context.Background(), s.provider, func(ctx context.Context, unit uow.UnitOfWork) (*IssueListPage, error) {
		items, err := unit.IssueUseCase().GetStaleIssues(ctx, staleFilter(days, status, limit))
		if err != nil {
			return nil, err
		}
		return projectStalePage(items)
	})
	return issueListOutcome(page, err)
}
