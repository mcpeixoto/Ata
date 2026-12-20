// The three prompts of the Mac's local server (AgentPrompts in Sources/Ata/AgentServer.swift),
// word for word.

export const PROMPTS = [
  {
    name: "daily_brief", title: "Daily brief",
    description: "What happened in yesterday's and today's meetings, and what is open.",
    arguments: [],
  },
  {
    name: "prepare_for_meeting", title: "Prepare for a meeting",
    description: "Everything past meetings say about a person or a topic.",
    arguments: [{ name: "topic", description: "A person's name or a topic", required: true }],
  },
  {
    name: "open_action_items", title: "Open action items",
    description: "Action items from recent meetings that nobody closed.",
    arguments: [{ name: "days", description: "How many days back, 1 to 90. Default 7.", required: false }],
  },
];

const dailyBrief = "Use the Ata tools. Call list_meetings with `after` set to yesterday's date. For each meeting, call get_meeting with transcript false and read the summary and notes. Then write: 1) one line per meeting with its time and people, 2) decisions made, 3) action items with who owns each, 4) anything I should follow up on today. If a meeting has no summary, read its transcript instead. Say so if there were no meetings.";
const prepare = (topic: string) => `I have a meeting about: ${topic}. Use the Ata tools. Call search_meetings with that query, and list_people to check the name. Read the three most recent matching meetings with get_meeting. Then tell me: what we last discussed, what was decided, what each side promised and whether it was done, and three questions I should ask. Quote the meeting title and date for each point.`;
const actionItems = (days: number) => `Use the Ata tools. Call list_meetings with \`after\` set to ${days} days ago, then get_meeting (transcript false) for each. Collect every action item from the summaries and notes. Group them by owner, oldest first, with the meeting title and date. Mark an item as done only if a later meeting says so.`;

/** The same recipes for apps that don't show a server's prompts. */
export const INSTRUCTIONS = [
  "Read-only access to the meetings this person recorded with Ata and chose to sync.",
  `For a daily brief: ${dailyBrief}`,
  "To prepare for a meeting about a person or a topic: call search_meetings with it and list_people to check the name, read the three most recent matches with get_meeting, then say what was last discussed, what was decided, what each side promised and whether it was done, and three questions to ask. Quote the meeting title and date for each point.",
  `For open action items, over the last 7 days unless asked otherwise: ${actionItems(7)}`,
].join("\n\n");

/** Null when the name or an argument is wrong. */
export function promptText(name: string, args: Record<string, string>): string | null {
  switch (name) {
    case "daily_brief":
      return dailyBrief;
    case "prepare_for_meeting": {
      const topic = args.topic?.trim();
      return topic ? prepare(topic) : null;
    }
    case "open_action_items": {
      if (args.days === undefined) return actionItems(7);
      return /^[+-]?\d{1,18}$/.test(args.days) ? actionItems(Math.min(90, Math.max(1, Number(args.days)))) : null;
    }
  }
  return null;
}
