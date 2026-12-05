import topics from "../config/productHelpTopics.json" with { type: "json" };

export const HELP_HOME = "https://github.com/AnuragTummapudi/Localflow";
// LocalFlow has no docs site: help articles link to the repo, each path kept as a fragment so links stay distinct.
export const DOCS_ORIGIN = `${HELP_HOME}#`;

export function bundledHelp(topic, reason) {
  const article = topics[topic];
  return {
    source: "bundled",
    reason,
    retrievedAt: null,
    articles: [
      { title: topic, url: DOCS_ORIGIN + article.path, path: article.path, text: article.text },
    ],
  };
}
