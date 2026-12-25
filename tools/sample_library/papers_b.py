"""Fictional sample papers, part two, and the manuscript under review."""

PAPERS = [
    dict(
        id="p-grounded",
        title="Grounded Verification of Scientific Claims with Page-Level Evidence",
        authors=["Marta Kowalski", "Tunde Adeyemi", "Yifan Sun"],
        year=2025, venue="Sample Transactions on Trustworthy NLP", kind="article",
        doi="10.0000/sample.2025.0301", pages_range="301-318", volume="4", issue="1",
        tags=["论断核查", "证据定位"], collections=["c-review"], starred=True,
        added=6, opened=0, progress=0.08, reading="reading",
        abstract="Generated statements about papers are easier to trust when they can be checked. We require every statement to carry a page and a quoted passage, reject those whose quote cannot be found, and measure what this does to accuracy and to the time readers need.",
        sections=[
            ("1 Introduction", [
                "A summary that cites a paper as a whole asks the reader to search it again. We study the effect of a stricter rule. Every generated statement names a page and quotes the passage it rests on.",
            ]),
            ("2 Method", [
                "[[method|A statement is kept only if its quote is found on the named page after normalising spaces and hyphenation.]] Statements that fail are returned to the model once and dropped if they fail again.",
                "[[data|Two annotators checked 3,200 statements about 160 papers for support, and agreed on 91 percent of them.]]",
            ]),
            ("3 Results", [
                "[[main|Requiring page-level evidence reduced unsupported statements from 19 percent to 6 percent.]] About one statement in nine was dropped, and most of the dropped ones were indeed wrong.",
                "TABLE",
                "[[speed|Readers verified statements 2.3 times faster when the page and the passage were highlighted than when only the paper was named.]]",
            ]),
            ("4 Remaining errors", [
                "[[remain|Most of the remaining errors quote a real sentence that does not support the statement attached to it.]] Finding the quote is therefore necessary and not sufficient.",
                "[[limit|Tables and figures were not covered, because a cell has no sentence to quote.]]",
            ]),
        ],
        table=("Table 1. Unsupported statements and checking time", [["Condition", "Unsupported", "Seconds each"], ["Paper named", "19%", "74"], ["Page named", "11%", "49"], ["Page and quote", "6%", "32"]]),
        summary="要求每条陈述带页码和原文引句，无依据陈述从 19% 降到 6%，读者核对速度提高到 2.3 倍。",
        knowledge=[
            ("method", "method", "归一化空格与连字符后，引句必须能在所称页面上找到，否则退回重写一次，再失败就丢弃。", ["k-evidence", "k-verification"]),
            ("data", "data", "两位标注者核对了 160 篇论文的 3,200 条陈述，一致率 91%。", ["k-benchmark"]),
            ("result", "main", "要求页级证据后，无依据陈述从 19% 降到 6%。", ["k-evidence", "k-hallucination"]),
            ("result", "speed", "高亮到页面和段落时，读者核对速度是只给论文名的 2.3 倍。", ["k-evidence"]),
            ("limitation", "remain", "剩余错误多为“引句真实存在，但并不支持该陈述”。", ["k-evidence", "k-stance"]),
            ("limitation", "limit", "未覆盖表格和图，因为单元格没有句子可引。", ["k-table"]),
        ],
    ),
    dict(
        id="p-reviewer",
        title="Language Models as Assistant Reviewers: A Controlled Study",
        authors=["Beatriz Ferreira", "Wei Jie Ng", "Signe Dahl"],
        year=2025, venue="Sample Proceedings on Peer Review", kind="conference",
        doi="10.0000/sample.2025.0088", pages_range="88-101",
        tags=["同行评议", "智能体", "幻觉"], collections=["c-review"], starred=False,
        added=5, opened=3, progress=0.0, reading="unread",
        abstract="We gave 84 reviewers comments drafted by a language model, with and without access to a library of papers, and recorded what they kept. Access to a library sharply reduces citations that cannot be verified. Judgements of novelty remain unreliable in both conditions.",
        sections=[
            ("1 Introduction", [
                "Reviewers are short of time and language models are fluent. Whether the combination improves reviews depends on what reviewers do with the drafts. We observed this directly in a controlled setting.",
            ]),
            ("2 Study design", [
                "[[data|The study covers 84 reviewers and 252 manuscripts, each reviewed once with drafted comments and once without.]]",
                "[[method|In the library condition the model could only cite papers that were present in a local collection of 5,100 papers.]] In the other condition it relied on what it remembered.",
            ]),
            ("3 Results", [
                "[[cite|Without a library, 27 percent of the cited works could not be verified; with the library the share fell to 4 percent.]]",
                "TABLE",
                "[[accept|Reviewers kept 61 percent of the drafted comments, most often after editing them.]] Comments on missing baselines were kept most often, and comments on writing least often.",
                "[[novel|The model overstated novelty in nearly half of the manuscripts, and reviewers corrected only a third of these judgements.]]",
            ]),
            ("4 Implications", [
                "[[claim|Drafted comments are useful as a checklist and should not be used to decide whether a contribution is new.]]",
                "[[limit|Participants knew they were being studied, which may have made them more careful than usual.]]",
            ]),
        ],
        table=("Table 1. Drafted comments by condition", [["", "No library", "Library"], ["Unverifiable citations", "27%", "4%"], ["Comments kept", "52%", "61%"], ["Novelty overstated", "49%", "46%"]]),
        summary="84 位审稿人的对照实验：接入本地论文库后，无法核实的引用从 27% 降到 4%；但新颖性判断两种条件下都不可靠。",
        knowledge=[
            ("data", "data", "84 位审稿人、252 份稿件，每份在有草稿和无草稿两种条件下各审一次。", ["k-peer-review", "k-benchmark"]),
            ("method", "method", "“论文库”条件下，模型只能引用本地 5,100 篇论文里存在的文献。", ["k-library", "k-agent"]),
            ("result", "cite", "没有论文库时 27% 的引用无法核实，有论文库时降到 4%。", ["k-library", "k-hallucination"]),
            ("result", "accept", "审稿人保留了 61% 的草稿意见，多数经过修改。", ["k-peer-review", "k-agent"]),
            ("result", "novel", "近一半稿件的新颖性被模型高估，审稿人只纠正了其中三分之一。", ["k-peer-review"]),
            ("limitation", "limit", "参与者知道自己在被研究，可能比平时更谨慎。", ["k-peer-review"]),
        ],
    ),
    dict(
        id="p-openweb",
        title="Open-Web Search Versus Curated Libraries for Review Agents",
        authors=["Hannah Weiss", "Rohan Patel"],
        year=2025, venue="Sample Workshop on Scholarly Agents", kind="preprint",
        doi="10.0000/sample.2025.0131", arxiv="2500.00131", pages_range="1-12",
        tags=["智能体", "论文库", "网络检索"], collections=["c-review"], starred=True,
        added=3, opened=0, progress=0.0, reading="unread",
        abstract="A review agent can search the open web or a library somebody maintains. We compare both on the same manuscripts. The library is more precise and easier to audit, the web covers more, and a library that says what it lacks combines the strengths of both.",
        sections=[
            ("1 Introduction", [
                "Agents that review papers need literature. The open web offers everything, including copies, drafts and pages about papers that are not papers. A curated library offers less and knows what it holds.",
            ]),
            ("2 Comparison", [
                "[[method|The same agent reviewed 140 manuscripts twice, once with web search and once with a library of 3,400 papers kept by the authors' group.]] Three senior reviewers judged each cited work for relevance.",
                "[[main|Evidence drawn from the curated library was relevant in 88 percent of cases, against 64 percent for open-web search.]]",
                "TABLE",
                "[[miss|The library missed 21 percent of the relevant work found on the web, nearly all of it published in the last year.]]",
            ]),
            ("3 Auditing", [
                "[[audit|Every library citation could be reopened six months later, while 17 percent of the web sources had moved or changed.]] For a review that may be disputed this matters more than coverage.",
            ]),
            ("4 Recommendation", [
                "[[claim|An agent should search the library first and report explicitly when the library holds no evidence, instead of filling the gap silently.]]",
                "[[limit|The library was maintained by experts for years, and a new collection will not reach this precision at once.]]",
            ]),
        ],
        table=("Table 1. Web search and curated library", [["", "Web", "Library"], ["Relevant evidence", "64%", "88%"], ["Relevant work missed", "8%", "21%"], ["Reopened after 6 months", "83%", "100%"]]),
        summary="同一批稿件上，自建论文库的证据相关率 88%，开放网络 64%；但论文库漏掉 21% 的新近工作，应明确报告“库内无证据”。",
        knowledge=[
            ("method", "method", "同一个智能体对 140 份稿件各审两次：一次用网络检索，一次用 3,400 篇的自建论文库。", ["k-agent", "k-library"]),
            ("result", "main", "论文库给出的证据 88% 相关，开放网络为 64%。", ["k-library"]),
            ("limitation", "miss", "论文库漏掉了网络能找到的 21% 相关工作，几乎都是近一年发表的。", ["k-library"]),
            ("result", "audit", "六个月后论文库引用全部可重新打开，17% 的网络来源已移动或改变。", ["k-library", "k-evidence"]),
            ("result", "claim", "智能体应先查论文库，库内无证据时明确报告，不要悄悄补上。", ["k-agent", "k-library"]),
        ],
    ),
    dict(
        id="p-tables",
        title="Extracting Structured Results from Tables in Scientific PDFs",
        authors=["Sora Nakamura", "Elena Ibarra", "Min-jun Cho"],
        year=2023, venue="Sample Journal of Document Engineering", kind="article",
        doi="10.0000/sample.2023.0164", pages_range="164-179", volume="16", issue="2",
        tags=["表格抽取", "PDF 解析"], collections=["c-parsing"], starred=False,
        added=33, opened=20, progress=0.45, reading="reading",
        abstract="Results in papers live in tables, and tables in PDFs are drawings. We evaluate extraction on 2,700 tables and describe the errors that change a reported number, which are fewer than the errors that change a layout but matter more.",
        sections=[
            ("1 Introduction", [
                "A PDF stores a table as lines and scattered characters. Rebuilding rows and columns is a guess, and a wrong guess can move a number under another heading without any visible sign.",
            ]),
            ("2 Evaluation", [
                "[[data|We annotated 2,700 tables from 940 papers cell by cell, including merged headers and units.]]",
                "[[main|Cell-level F1 was 0.91 for tables with ruled lines and 0.72 for tables without them.]]",
                "TABLE",
                "[[header|Merged header cells caused 44 percent of the errors that attached a number to the wrong column.]]",
            ]),
            ("3 Repair", [
                "[[method|A second pass compares each extracted number with the numbers mentioned in the text and flags the cells that disagree.]] The check catches a quarter of the wrong cells and raises few false alarms.",
            ]),
            ("4 Limitations", [
                "[[limit|Tables that continue over a page break were counted as two tables.]] Images of tables were not evaluated.",
            ]),
        ],
        table=("Table 1. Cell-level F1 by table style", [["Style", "Share", "F1"], ["Ruled", "38%", "0.91"], ["Header rules only", "41%", "0.83"], ["No rules", "21%", "0.72"]]),
        summary="2,700 张表的逐格评测：有框线的表 F1 为 0.91，无框线只有 0.72；合并表头造成 44% 的错列。",
        knowledge=[
            ("data", "data", "逐格标注了 940 篇论文中的 2,700 张表，包括合并表头和单位。", ["k-table", "k-benchmark"]),
            ("result", "main", "有框线表格的单元格 F1 为 0.91，无框线为 0.72。", ["k-table"]),
            ("result", "header", "44% 的错列来自合并的表头单元格。", ["k-table"]),
            ("method", "method", "第二遍把抽出的数字与正文提到的数字比对，标出不一致的单元格。", ["k-table", "k-verification"]),
            ("limitation", "limit", "跨页表格被算作两张表。", ["k-table"]),
        ],
    ),
    dict(
        id="p-concepts",
        title="Concept Graphs for Long-Term Research Reading",
        authors=["Nils Bergstrom", "Thandiwe Mbeki"],
        year=2024, venue="Sample Conference on Human-Information Interaction", kind="conference",
        doi="10.0000/sample.2024.0402", pages_range="402-415",
        tags=["概念图谱", "阅读", "知识库"], collections=["c-reading"], starred=False,
        added=21, opened=8, progress=0.27, reading="reading",
        abstract="Researchers read the same field for years and forget most of it. We gave 46 of them a graph of the concepts in their own library and followed them for ten weeks. The graph helps to find passages again once a library is large enough.",
        sections=[
            ("1 Introduction", [
                "Reading software remembers files. Researchers remember ideas, and an idea is usually spread over several papers. A graph of concepts offers a second way into the same library.",
            ]),
            ("2 The graph", [
                "[[method|Concepts are extracted from every paper, merged when their definitions agree, and linked when they are discussed in the same passage.]] Selecting a concept lists the passages that define, use or dispute it.",
                "[[data|Forty-six researchers used the system with their own libraries for ten weeks.]]",
            ]),
            ("3 Findings", [
                "[[main|Participants found a passage they had read before 1.8 times faster with the graph than with search alone.]]",
                "TABLE",
                "[[small|In libraries of fewer than forty papers the graph gave no measurable benefit.]] Small libraries are remembered well enough without help.",
                "[[merge|Wrongly merged concepts were the most frequent complaint, and participants wanted to split them by hand.]]",
            ]),
            ("4 Conclusion", [
                "[[claim|A concept graph should stay editable, because its owner knows the field better than the extractor does.]]",
                "[[limit|All participants volunteered and most had large libraries already.]]",
            ]),
        ],
        table=("Table 1. Seconds to find a known passage", [["Library size", "Search", "Search and graph"], ["Under 40", "38", "37"], ["40 to 200", "71", "42"], ["Over 200", "104", "55"]]),
        summary="46 位研究者用了十周：论文库超过 40 篇后，概念图谱让人找回读过的段落快 1.8 倍；图谱应当允许手工修改。",
        knowledge=[
            ("method", "method", "从每篇论文抽取概念，定义一致就合并，同段出现就连边。", ["k-concept-graph"]),
            ("data", "data", "46 位研究者在自己的论文库上使用了十周。", ["k-benchmark"]),
            ("result", "main", "配合图谱找回读过的段落，比只用搜索快 1.8 倍。", ["k-concept-graph"]),
            ("result", "small", "少于 40 篇的论文库看不到收益。", ["k-concept-graph", "k-library"]),
            ("result", "claim", "概念图谱应当可以编辑，因为使用者比抽取器更懂领域。", ["k-concept-graph"]),
        ],
    ),
]

MANUSCRIPT = dict(
    id="m-localrev",
    title="LocalRev: A Library-Grounded Agent for Reviewing Manuscripts",
    authors=["Anonymous Authors"],
    year=2026, venue="Manuscript under review", kind="manuscript", doi="", pages_range="",
    tags=["待审稿件"], collections=[], starred=False, added=2, opened=0, progress=0.0, reading="unread",
    abstract="We present LocalRev, an agent that reviews manuscripts against a local library of papers. LocalRev retrieves evidence, drafts comments and attaches a passage to each of them. On our corpus it reaches a recall at ten of 0.89 and its comments are accepted by most reviewers.",
    sections=[
        ("1 Introduction", [
            "Peer review takes time that few researchers have. Agents promise relief but often cite work that does not exist. LocalRev answers from a library that its users maintain, so every citation can be opened.",
            "[[curated|A curated library gives more precise evidence than open-web search [8], and we therefore restrict the agent to the library.]] The agent never consults other sources.",
        ]),
        ("2 Corpus", [
            "[[corpus|Our corpus contains 212 papers from three venues, all published between 2019 and 2024.]] Papers were converted to text with a standard extractor.",
            "[[columns|Column layout does not affect the quality of the extracted text, so no layout analysis was applied.]]",
        ]),
        ("3 Retrieval", [
            "[[passage|Paragraph-sized passages are better than any larger unit [1], and we index paragraphs of about 180 tokens.]] The first hundred results are reordered by a cross-encoder.",
            "[[polarity|Dense retrievers capture the polarity of a claim, so no explicit stance detection is needed.]]",
            "[[prior|Following the citation graph improves retrieval in all settings, and LocalRev applies a citation prior to every query.]]",
        ]),
        ("4 Results", [
            "[[recall|LocalRev reaches a recall at ten of 0.89 on the held-out questions, as shown in Table 1.]]",
            "TABLE",
            "[[accept|Reviewers accept most of the comments drafted by such systems, and we expect the same for LocalRev.]] We did not run a study with reviewers.",
            "[[verify|Showing the page and the passage makes comments faster to verify.]] The interface highlights both.",
        ]),
        ("5 Limitations", [
            "[[size|The corpus of 198 papers is small, and results may change with a larger library.]] The library must be updated by hand.",
        ]),
    ],
    table=("Table 1. Recall at ten on held-out questions", [["System", "Recall@10"], ["Sparse index", "0.73"], ["Dense index", "0.79"], ["LocalRev", "0.87"]]),
)
