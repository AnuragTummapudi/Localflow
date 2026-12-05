import type { ComponentType } from "react";
import { Calendar, Key, Link2, Network, SkillStack, Terminal } from "../icons";
import { ACCOUNT_SERVICE_ENABLED } from "../../config/constants";

export type IntegrationsSection = "connectors" | "skills" | "calendars" | "api" | "mcp" | "cli";

export const DEFAULT_INTEGRATIONS_SECTION: IntegrationsSection = "calendars";

type IntegrationsSectionGroup = {
  id: "assistant" | "meetings" | "developer";
  sections: readonly IntegrationsSection[];
};

const ALL_SECTION_GROUPS: IntegrationsSectionGroup[] = [
  { id: "meetings", sections: ["calendars"] },
  // Connectors, the hosted API and MCP need a paid account; without an account service they're hidden.
  { id: "assistant", sections: ACCOUNT_SERVICE_ENABLED ? ["connectors", "skills"] : ["skills"] },
  // The command line tool is OpenWhispr's npm package, so LocalFlow without an account service leaves it out.
  { id: "developer", sections: ACCOUNT_SERVICE_ENABLED ? ["api", "mcp", "cli"] : [] },
];

export const INTEGRATIONS_SECTION_GROUPS: ReadonlyArray<IntegrationsSectionGroup> =
  ALL_SECTION_GROUPS.filter((group) => group.sections.length > 0);

export const INTEGRATIONS_SECTION_ICONS: Record<
  IntegrationsSection,
  ComponentType<{ size?: number; className?: string }>
> = {
  connectors: Link2,
  skills: SkillStack,
  calendars: Calendar,
  api: Key,
  mcp: Network,
  cli: Terminal,
};

export type SectionMeta =
  { kind: "count"; value: number } | { kind: "badge"; badge: "pro" | "free" };

export interface SectionMetaInput {
  isPaid: boolean;
  /** The organization restricts personal API access, so no plan would unlock it. */
  apiAccessRestricted: boolean;
  /** Connectors decide their plan and org policy as the Connectors pane does. */
  connectors: { isPaid: boolean; blockedByOrg: boolean; ready: number };
  connectedCalendars: number;
}

/** The status shown beside a section in the nav: what's connected, or which plan it needs. */
export function sectionMeta(
  section: IntegrationsSection,
  { isPaid, apiAccessRestricted, connectors, connectedCalendars }: SectionMetaInput
): SectionMeta | null {
  switch (section) {
    case "connectors":
      // Turned off by the organization: no plan would change that, and no login can act.
      if (connectors.blockedByOrg) return null;
      if (!connectors.isPaid) return { kind: "badge", badge: "pro" };
      return connectors.ready > 0 ? { kind: "count", value: connectors.ready } : null;
    case "calendars":
      return connectedCalendars > 0 ? { kind: "count", value: connectedCalendars } : null;
    case "skills":
      return null;
    case "api":
    case "mcp":
      return isPaid || apiAccessRestricted ? null : { kind: "badge", badge: "pro" };
    case "cli":
      // Local mode is free; saying so is the point of surfacing it to free plans.
      return isPaid ? null : { kind: "badge", badge: "free" };
  }
}

export const INTEGRATIONS_SECTIONS: readonly IntegrationsSection[] =
  INTEGRATIONS_SECTION_GROUPS.flatMap((group) => group.sections);
