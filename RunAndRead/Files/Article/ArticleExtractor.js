// Finds the article on the page it runs in and returns it as JSON:
//   { "title": "...", "author": "...", "paragraphs": ["...", "..."], "approximate": false }
//
// Three steps, the first one that finds text wins:
//   1. The rule for this site, if SOURCES has one.
//   2. Readability, which works on most articles.
//   3. All the text on the page.
// "approximate" is true when a step that should have worked did not, so the text may
// contain menus or comments and the app asks the user to check it.
//
// To support a new site, add one entry to SOURCES. A rule only runs on its own site, and
// one that fails or finds nothing is skipped, so it cannot break the other sites.
//
// The same file is used by the iOS and the Android app: keep both copies identical.
// It runs together with Readability.js (Mozilla, Apache License 2.0) and never
// changes the page: Readability works on a copy.

const BLOCK_TAGS = new Set([
    "ADDRESS", "ARTICLE", "ASIDE", "BLOCKQUOTE", "DD", "DIV", "DL", "DT", "FOOTER",
    "H1", "H2", "H3", "H4", "H5", "H6", "HEADER", "HR", "LI", "MAIN", "OL", "P",
    "PRE", "SECTION", "TABLE", "TBODY", "TD", "TH", "THEAD", "TR", "UL"
]);

// Nothing in these is worth reading aloud.
const SILENT_TAGS = new Set([
    "AUDIO", "BUTTON", "CANVAS", "FIGCAPTION", "FORM", "IFRAME", "MATH", "NAV", "NOSCRIPT",
    "SCRIPT", "SELECT", "STYLE", "SVG", "TEMPLATE", "TEXTAREA", "VIDEO"
]);

function cleanText(text) {
    return (text || "").replace(/\s+/g, " ").trim();
}

// Text of an element, one string per paragraph, heading or list item.
function paragraphsOf(root) {
    const paragraphs = [];
    let current = "";

    function flush() {
        const text = cleanText(current);
        // Skips separators such as "***" and reference marks: there is nothing to say.
        if (/[\p{L}\p{N}]/u.test(text)) {
            paragraphs.push(text);
        }
        current = "";
    }

    function visit(node, keepLines) {
        if (node.nodeType === Node.TEXT_NODE) {
            if (!keepLines) {
                current += node.data;
                return;
            }
            node.data.split("\n").forEach((line, index) => {
                if (index > 0) {
                    flush();
                }
                current += line;
            });
            return;
        }
        if (node.nodeType !== Node.ELEMENT_NODE) {
            return;
        }
        const tag = node.tagName.toUpperCase();
        if (SILENT_TAGS.has(tag)) {
            return;
        }
        // Footnote marks: "[1]" in the middle of a sentence.
        if (tag === "SUP" && /^\s*\[?[\d*†‡]+\]?\s*$/.test(node.textContent)) {
            return;
        }
        if (tag === "BR") {
            flush();
            return;
        }
        const isBlock = BLOCK_TAGS.has(tag);
        if (isBlock) {
            flush();
        }
        node.childNodes.forEach(child => visit(child, keepLines || tag === "PRE"));
        if (isBlock) {
            flush();
        }
    }

    visit(root, false);
    flush();
    return paragraphs;
}

// X (Twitter): a long article, or a single post. Readability would mix in the replies.
const xSource = {
    matches: () => /(^|\.)(x|twitter)\.com$/.test(location.hostname),
    read() {
        const [handle, , id] = location.pathname.split("/").filter(Boolean);
        const authorLink = [...document.querySelectorAll(`a[href="/${CSS.escape(handle || "")}"]`)]
            .find(link => cleanText(link.textContent) && !cleanText(link.textContent).startsWith("@"));
        const author = cleanText(authorLink?.textContent) || (handle ? "@" + handle : "");

        const body = document.querySelector("[data-article-body-html]")
            || document.querySelector('[data-article-part="body"]');
        if (body) {
            const title = cleanText(document.querySelector('[data-article-part="title"]')?.textContent);
            return { title: title || cleanText(document.title), author, paragraphs: paragraphsOf(body) };
        }

        const posts = [...document.querySelectorAll("article")];
        const post = posts.find(item => id && item.querySelector(`a[href*="/status/${CSS.escape(id)}"]`)) || posts[0];
        const text = post?.querySelector("div[lang][dir]");
        return text && {
            title: `Post by ${author}`,
            author,
            // Line breaks of a post are plain "\n" characters.
            paragraphs: text.innerText.split("\n").map(cleanText).filter(Boolean)
        };
    }
};

// Medium, also on the own domains of its publications. Readability finds the article,
// this only removes the labels around it.
const mediumSource = {
    matches: () => /(^|\.)medium\.com$/.test(location.hostname)
        || document.querySelector('meta[property="al:android:package"]')?.content === "com.medium.reader",
    read() {
        const article = readWithReadability();
        const imageHint = /^Press enter or click to view image in full size$/i;
        const label = /^(Member-only story|Listen|Share|Follow|\d+ min read|.{1,20} ago|\p{L}{3,9} \d{1,2}(, \d{4})?)$/iu;
        return article && {
            ...article,
            paragraphs: article.paragraphs
                // The labels stand above the text; the same words further down may be real.
                .filter((text, index) => !imageHint.test(text) && !(index < 8 && label.test(text)))
        };
    }
};

const SOURCES = [xSource, mediumSource];

function readWithReadability() {
    const page = document.cloneNode(true);
    // Reference lists of an encyclopedia or a paper: minutes of citations.
    page.querySelectorAll('.references, .reflist, [role="doc-endnotes"], [role="doc-bibliography"]')
        .forEach(list => list.remove());
    // Folded sections, as on the phone version of Wikipedia. Readability drops hidden elements,
    // but these are part of the article, only closed until the reader taps them.
    page.querySelectorAll('[hidden="until-found"]')
        .forEach(section => section.removeAttribute("hidden"));
    const article = new Readability(page).parse();
    if (!article) {
        return null;
    }
    // DOMParser keeps the result inert: no script runs and no image is loaded.
    const content = new DOMParser().parseFromString(article.content || "", "text/html");
    const byline = cleanText(article.byline).replace(/^by\s+/i, "");
    return {
        title: cleanText(article.title) || cleanText(document.title),
        author: byline && byline.length <= 100
            ? byline
            : cleanText(article.siteName) || siteName(),
        paragraphs: paragraphsOf(content.body)
    };
}

function readWholePage() {
    return {
        title: cleanText(document.title),
        author: siteName(),
        paragraphs: document.body ? paragraphsOf(document.body) : []
    };
}

function siteName() {
    return location.hostname.replace(/^www\./, "");
}

// The result of one step, or null when it failed or found no text.
function attempt(step) {
    try {
        const article = step();
        return article?.paragraphs?.length ? article : null;
    } catch (error) {
        return null;
    }
}

function extractArticle() {
    let approximate = false;
    for (const source of SOURCES) {
        if (!attemptMatch(source)) {
            continue;
        }
        const article = attempt(source.read);
        if (article) {
            return JSON.stringify({ ...article, approximate: false });
        }
        // The site has changed: what the next steps find is a best effort.
        approximate = true;
    }
    const article = attempt(readWithReadability);
    if (article) {
        return JSON.stringify({ ...article, approximate });
    }
    return JSON.stringify({ ...readWholePage(), approximate: true });
}

function attemptMatch(source) {
    try {
        return source.matches();
    } catch (error) {
        return false;
    }
}
