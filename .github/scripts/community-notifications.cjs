const staffTeams = ['company', 'external'];
// Legacy automation accounts can have GitHub's "User" type.
const botLogins = new Set();
// Starts an Amp investigation of an issue. The agent acts on GitHub with a maintainer's
// credentials, so the label counts only when a staff member adds it.
const investigateLabel = 'agent:investigate';

// Listing members also verifies team visibility: a missing team or permission
// must fail the run, not misclassify who is staff.
async function isStaff(github, login, hasTeamToken) {
  if (!hasTeamToken) {
    throw new Error('The Tuist CI GitHub App token (organization Members: read) is missing.');
  }
  for (const team of staffTeams) {
    const members = await github.paginate(github.rest.teams.listMembersInOrg, {
      org: 'tuist',
      team_slug: team,
      per_page: 100,
    });
    if (members.some((member) => member.login.toLowerCase() === login.toLowerCase())) return true;
  }
  return false;
}

async function communityNotification({ github, context, hasTeamToken }) {
  if (context.repo.owner !== 'tuist' || context.repo.repo !== 'tuist') return null;
  if (context.payload.action !== 'opened') return null;

  const isPullRequest = context.eventName === 'pull_request_target';
  if (!isPullRequest && context.eventName !== 'issues') return null;
  const item = isPullRequest ? context.payload.pull_request : context.payload.issue;
  if (!item || (!isPullRequest && item.pull_request)) return null;

  const author = item.user;
  const login = author.login.toLowerCase();
  if (author.type === 'Bot' || login.endsWith('[bot]') || botLogins.has(login)) return null;

  if (await isStaff(github, login, hasTeamToken)) return null;

  const kind = isPullRequest ? (item.draft ? 'draft pull request' : 'pull request') : 'issue';
  const url = `https://github.com/tuist/tuist/${isPullRequest ? 'pull' : 'issues'}/${item.number}`;
  const summary = `New community ${kind} #${item.number} by ${author.login}`;

  return {
    text: summary,
    unfurl_links: false,
    unfurl_media: false,
    blocks: [
      { type: 'header', text: { type: 'plain_text', text: `New community ${kind}`, emoji: true } },
      // Contributor content stays plain text so titles cannot ping Slack users
      // or inject links. GitHub titles are shorter than Slack's 3,000-char limit.
      { type: 'section', text: { type: 'plain_text', text: item.title, emoji: false } },
      { type: 'context', elements: [{ type: 'plain_text', text: `tuist/tuist #${item.number} · ${author.login}` }] },
      {
        type: 'actions',
        elements: [{
          type: 'button',
          text: { type: 'plain_text', text: isPullRequest ? 'Review pull request' : 'Triage issue' },
          url,
          action_id: 'open_community_contribution',
        }],
      },
    ],
  };
}

// The event for the Amp listener (.amp/plugins/github-community-issues.ts), or null. Checks who
// added the label, not who wrote the issue: issue forms can add labels for any author.
async function investigationRequest({ github, context, hasTeamToken }) {
  if (context.repo.owner !== 'tuist' || context.repo.repo !== 'tuist') return null;
  const { action, issue, label, sender } = context.payload;
  if (context.eventName !== 'issues' || action !== 'labeled') return null;
  if (label?.name !== investigateLabel || !issue || issue.pull_request) return null;
  if (!sender || sender.type !== 'User' || !(await isStaff(github, sender.login, hasTeamToken))) return null;

  return {
    action,
    label: { name: label.name },
    sender: { login: sender.login },
    repository: { full_name: 'tuist/tuist' },
    issue: {
      number: issue.number,
      title: issue.title,
      updated_at: issue.updated_at,
      user: { login: issue.user?.login },
    },
  };
}

module.exports = { communityNotification, investigationRequest };
