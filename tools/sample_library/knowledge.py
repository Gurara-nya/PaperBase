"""Concepts, claims, review findings and activity of the sample library."""

COLLECTIONS = [
    dict(id="c-retrieval", name="证据检索", color=1, note="分段、召回、融合与重排"),
    dict(id="c-review", name="审稿与核查", color=5, note="智能体审稿、论断核查、证据定位"),
    dict(id="c-parsing", name="PDF 解析", color=4, note="版面分析与表格抽取"),
    dict(id="c-reading", name="阅读与知识库", color=2, note="概念图谱与长期阅读"),
]

CONCEPTS = [
    ("k-passage", "检索段落", "Retrieval passage", "被编码、入索引并返回给使用者的文本单位；长度称为索引粒度。"),
    ("k-recall", "召回率 Recall@k", "Recall at k", "前 k 条结果中找回的标准证据所占比例。"),
    ("k-dense", "稠密检索", "Dense retrieval", "用向量相似度找段落，擅长换说法，不擅长罕见术语。"),
    ("k-sparse", "稀疏检索", "Sparse retrieval", "按词面匹配的倒排索引，对罕见术语可靠。"),
    ("k-hybrid", "混合检索", "Hybrid retrieval", "把稀疏与稠密两路结果融合排序。"),
    ("k-rerank", "重排", "Reranking", "由更慢的模型通读候选段落后重新排序。"),
    ("k-layout", "版面分析", "Layout analysis", "先识别页面上的块和阅读顺序，再抽取文字。"),
    ("k-table", "表格抽取", "Table extraction", "把 PDF 里画出来的表格还原成行列结构。"),
    ("k-stance", "立场判断", "Stance detection", "判断一段文字是支持还是反驳某个论断。"),
    ("k-evidence", "页级证据", "Page-level evidence", "每条陈述都带页码和可在原文中找到的引句。"),
    ("k-verification", "论断核查", "Claim verification", "用文献证据检查一条陈述是否成立。"),
    ("k-hallucination", "无依据陈述", "Unsupported statement", "生成内容里找不到来源支持的部分，包括虚构引用。"),
    ("k-library", "自建论文库", "Curated library", "由使用者维护、范围已知、可随时复查的论文集合。"),
    ("k-agent", "审稿智能体", "Review agent", "检索文献、起草审稿意见并给出依据的程序。"),
    ("k-peer-review", "同行评议", "Peer review", "由同领域研究者评判稿件的制度。"),
    ("k-citation", "引文先验", "Citation prior", "利用论文之间的引用关系调整检索排序。"),
    ("k-concept-graph", "概念图谱", "Concept graph", "由论文里的概念和它们的共现关系组成的图。"),
    ("k-benchmark", "评测数据", "Evaluation data", "用来衡量方法好坏的问题、标注或参与者。"),
]

# Links beyond co-occurrence in one knowledge item: (from, to, label)
LINKS = [
    ("k-hybrid", "k-sparse", "包含"), ("k-hybrid", "k-dense", "包含"),
    ("k-rerank", "k-passage", "影响最佳长度"), ("k-verification", "k-stance", "需要"),
    ("k-evidence", "k-hallucination", "减少"), ("k-library", "k-hallucination", "减少"),
    ("k-agent", "k-library", "查询"), ("k-agent", "k-peer-review", "辅助"),
    ("k-layout", "k-passage", "决定切分"), ("k-citation", "k-recall", "提高或降低"),
    ("k-concept-graph", "k-library", "索引"), ("k-verification", "k-evidence", "依赖"),
]

# (id, text, topic, [(paper, key, stance, note)])
CLAIMS = [
    ("cl-passage", "段落级（约 180 词元）是最好的检索粒度", "证据检索", [
        ("p-granularity", "main", "supports", "单阶段检索下段落最好"),
        ("p-overlap", "main", "refutes", "加入重排后 512 词元更好"),
        ("p-overlap", "claim", "qualifies", "最佳长度取决于整条流水线"),
        ("p-granularity", "limit", "qualifies", "原作者未测试重排")]),
    ("cl-polarity", "稠密检索能区分支持与反驳的证据", "审稿与核查", [
        ("p-polarity", "main", "refutes", "前五条中 38% 与论断矛盾"),
        ("p-polarity", "claim", "refutes", "需要单独的立场判断"),
        ("p-grounded", "remain", "refutes", "真实引句也可能并不支持陈述")]),
    ("cl-library", "自建论文库比开放网络更适合智能体审稿", "审稿与核查", [
        ("p-openweb", "main", "supports", "证据相关率 88% 对 64%"),
        ("p-reviewer", "cite", "supports", "无法核实的引用从 27% 降到 4%"),
        ("p-openweb", "audit", "supports", "半年后仍可全部复查"),
        ("p-openweb", "miss", "qualifies", "会漏掉 21% 的新近工作")]),
    ("cl-page", "页级证据让审阅意见更可靠也更快核对", "审稿与核查", [
        ("p-grounded", "main", "supports", "无依据陈述 19% → 6%"),
        ("p-grounded", "speed", "supports", "核对速度 2.3 倍"),
        ("p-grounded", "remain", "qualifies", "找到引句是必要条件，不是充分条件")]),
    ("cl-layout", "双栏排版会损害文本抽取与召回", "PDF 解析", [
        ("p-layout", "rate", "supports", "23% 的页面被串栏"),
        ("p-layout", "main", "supports", "按版面切分后 0.72 → 0.81"),
        ("p-layout", "single", "qualifies", "单栏论文没有差别")]),
    ("cl-hybrid", "混合检索在各类查询上都不差于单一路线", "证据检索", [
        ("p-hybrid", "main", "supports", "每组最好或并列最好"),
        ("p-hybrid", "rare", "supports", "补上稠密检索的稀有词短板"),
        ("p-hybrid", "limit", "qualifies", "两路都没召回就无能为力")]),
    ("cl-citation", "引文关系总能提高文献检索效果", "证据检索", [
        ("p-citation", "main", "supports", "宽泛主题 0.71 → 0.79"),
        ("p-citation", "recent", "refutes", "近一年论文下降 6 个百分点"),
        ("p-citation", "claim", "qualifies", "适合综览，不适合追新")]),
    ("cl-graph", "概念图谱能帮助长期阅读", "阅读与知识库", [
        ("p-concepts", "main", "supports", "找回旧段落快 1.8 倍"),
        ("p-concepts", "small", "qualifies", "少于 40 篇时没有收益")]),
]

# (id, section, key, verdict, severity, title, comment, suggestion, evidence, decision)
FINDINGS = [
    ("f1", "3 Retrieval", "polarity", "contradicted", "major", "把稠密检索当作立场判断",
     "库内证据与这句话相反：稠密检索器前五条结果中有 38% 与论断矛盾，支持与反驳的相似度几乎相同。这直接影响 LocalRev 给出的依据是否成立。",
     "加入单独的立场判断步骤，或报告前若干条结果中矛盾证据的比例。",
     [("p-polarity", "main", "refutes"), ("p-polarity", "claim", "refutes")], "accepted"),
    ("f2", "2 Corpus", "columns", "contradicted", "major", "忽略了双栏排版的影响",
     "库内一篇 9,400 页的测量显示，普通抽取会在 23% 的页面上把两栏串行，受影响页面的召回率从 0.79 降到 0.52。稿件没有给出自己的检查结果。",
     "抽样检查抽取质量，或改用按版面切分的抽取方式并重跑表 1。",
     [("p-layout", "rate", "refutes"), ("p-layout", "effect", "refutes")], "open"),
    ("f3", "4 Results", "recall", "inconsistent", "major", "正文与表 1 的数字不一致",
     "摘要和正文写 Recall@10 为 0.89，表 1 中 LocalRev 的数值是 0.87。",
     "核对原始结果，统一摘要、正文与表格。", [], "open"),
    ("f4", "3 Retrieval", "passage", "doubtful", "major", "段落粒度的结论被说得过满",
     "引用的 [1] 确实显示段落优于更大的单位，但只测了单阶段检索。稿件自己用了重排，而库内另一项研究在有重排时得到相反的结果（512 词元 0.86，180 词元 0.83）。",
     "把“任何更大的单位”改为有条件的表述，并在 LocalRev 的流水线上比较 180 与 512 词元。",
     [("p-granularity", "main", "supports"), ("p-overlap", "main", "refutes"), ("p-granularity", "limit", "qualifies")], "open"),
    ("f5", "3 Retrieval", "prior", "contradicted", "minor", "引文先验并非处处有效",
     "库内证据显示引文先验让近 12 个月论文的召回率下降 6 个百分点，“in all settings”不成立，且原句没有给出引用。",
     "限定适用范围，并对近期论文关闭该先验。",
     [("p-citation", "recent", "refutes"), ("p-citation", "main", "supports")], "open"),
    ("f6", "4 Results", "accept", "uncited", "minor", "关键陈述缺少引用",
     "“审稿人会接受大部分意见”没有给出处。库内有一项对照研究报告保留率为 61%，且多数经过修改；同一研究还指出新颖性判断不可靠。",
     "引用该研究，并说明这是推测，不是 LocalRev 的结果。",
     [("p-reviewer", "accept", "supports"), ("p-reviewer", "novel", "qualifies")], "open"),
    ("f7", "5 Limitations", "size", "inconsistent", "minor", "语料规模前后不一",
     "第 2 节写 212 篇，第 5 节写 198 篇。", "统一数字；若有剔除，说明剔除标准。", [], "accepted"),
    ("f8", "1 Introduction", "curated", "supported", "note", "论文库优于开放网络：有据，但代价没提",
     "库内证据支持精度更高（88% 对 64%）。同一来源也指出论文库会漏掉 21% 的相关新工作，稿件应在局限中说明。",
     "在第 5 节补充覆盖率的代价，并说明库内无证据时智能体如何报告。",
     [("p-openweb", "main", "supports"), ("p-openweb", "miss", "qualifies")], "open"),
    ("f9", "4 Results", "verify", "supported", "note", "页级证据加快核对：有据",
     "与库内研究一致：高亮到页面和段落时核对速度是只给论文名的 2.3 倍。原句缺引用。",
     "补上引用即可。", [("p-grounded", "speed", "supports")], "dismissed"),
]

# (minutes ago, agent, tool, query, hits, ms, ok, papers)
CALLS = [
    (14, "审稿助手", "search_evidence", "dense retrieval polarity contradicted claims", 6, 184, True, ["p-polarity", "p-grounded"]),
    (15, "审稿助手", "get_claim", "稠密检索能区分支持与反驳的证据", 3, 41, True, ["p-polarity", "p-grounded"]),
    (16, "审稿助手", "search_evidence", "two-column layout text extraction quality", 5, 171, True, ["p-layout", "p-tables"]),
    (18, "审稿助手", "open_passage", "Reading Two-Column Papers · 第 1 页", 1, 28, True, ["p-layout"]),
    (47, "综述写作", "search_evidence", "citation prior recent papers recall", 4, 162, True, ["p-citation"]),
    (52, "综述写作", "find_similar", "Citation Graphs as a Prior for Literature Retrieval", 5, 96, True, ["p-citation", "p-hybrid"]),
    (190, "审稿助手", "search_evidence", "quantum error correction decoder", 0, 133, True, []),
    (1450, "综述写作", "list_papers", "合集：审稿与核查", 5, 22, True, []),
    (1466, "综述写作", "search_evidence", "local library versus open web for agents", 7, 205, True, ["p-openweb", "p-reviewer"]),
    (2900, "实验脚本", "search_evidence", "passage length reranker", 0, 0, False, []),
    (2904, "实验脚本", "list_papers", "全部", 14, 25, True, []),
    (4400, "审稿助手", "get_paper", "p-reviewer", 1, 19, True, ["p-reviewer"]),
]

# Agent queries per day, oldest first, for the overview chart.
DAILY_CALLS = [4, 9, 6, 14, 11, 3, 0, 8, 17, 12, 22, 9, 5, 12]

KEYS = [
    dict(id="key-review", name="审稿助手", prefix="pb_demo_rv", scopes=["search", "read", "claims"], created=20, enabled=True),
    dict(id="key-survey", name="综述写作", prefix="pb_demo_sv", scopes=["search", "read"], created=11, enabled=True),
    dict(id="key-script", name="实验脚本", prefix="pb_demo_lab", scopes=["read"], created=6, enabled=False),
]

# Records without a printed paper, to show the states a real library has.
STUBS = [
    dict(id="p-scan", title="Reading Order Recovery for Scanned Proceedings", authors=["Olga Marin"], year=1998,
         venue="Sample Archive Reports", kind="article", doi="", tags=["扫描件"], collections=["c-parsing"], added=8,
         state="failed", note="扫描件没有文字层，需要先做 OCR", abstract="A scanned report on recovering reading order. Included to show how a failed parse looks.",
         scan=["Bound proceedings were typed in two columns and later photographed page by page. What remains is a picture of each page and no record of the order in which its lines were meant to be read.",
               "We cut each picture along its white gaps, joined the pieces that share a left edge, and read the columns from the top. On ninety-four pages the order was right for eighty-one of them.",
               "Most of the thirteen failures had a figure that crossed both columns. The rest were pages so crooked that the gap between the columns could not be found.",
               "A page of this kind has no text to search. Before anything can be looked up in it, the letters have to be recognised."]),
    dict(id="p-nofile", title="Evidence Highlighting and Reader Trust", authors=["Leila Rahimi", "Tom Becker"], year=2021,
         venue="Sample Conference on Human-Information Interaction", kind="conference", doi="10.0000/sample.2021.0219",
         tags=["证据定位"], collections=["c-reading"], added=7, state="nofile", note="只有题录，没有 PDF",
         abstract="Bibliographic record without a file. Included to show how a missing original looks."),
    dict(id="p-duplicate", title="Hybrid Sparse-Dense Retrieval for Technical Vocabulary (preprint)", authors=["Camille Moreau", "Arjun Chandra"],
         year=2023, venue="Sample Preprints", kind="preprint", doi="", arxiv="2300.00311", tags=["混合检索"], collections=[], added=4,
         state="waiting", note="", duplicate_of="p-hybrid", file_of="p-hybrid",
         abstract="Preprint of a paper that is already in the library. Included to show how a suspected duplicate looks."),
]

HIGHLIGHTS = [
    ("p-granularity", "main", 0, "和 Petrov 2025 的结论对照着看，差别在有没有重排。", 1),
    ("p-granularity", "limit", 3, "", 1),
    ("p-layout", "rate", 0, "23% 比预想高，导入时应该抽查双栏页面。", 0),
    ("p-polarity", "main", 2, "", 2),
    ("p-polarity", "claim", 1, "审稿流程里要单独加立场判断。", 2),
    ("p-grounded", "method", 1, "", 0),
]
