"""Fictional sample papers, part one.

`[[key|sentence]]` marks a sentence the knowledge base quotes. The builder
strips the marks, prints the paper and looks the sentence up in the finished
PDF, so a quote and its page can never drift apart.
"""

PAPERS = [
    dict(
        id="p-granularity",
        title="Passage Granularity and Evidence Recall in Scientific Question Answering",
        authors=["Mei Lin", "Chidi Okafor", "Jonas Brandt"],
        year=2024, venue="Sample Proceedings on Document Intelligence", kind="conference",
        doi="10.0000/sample.2024.0117", pages_range="117-126",
        tags=["分段", "召回率", "问答"], collections=["c-retrieval"], starred=True,
        added=26, opened=1, progress=0.62, reading="reading",
        abstract="Retrieval systems for scientific text must first decide how large a passage is. We compare sentences, paragraphs, sections and whole papers as the unit of retrieval over 4,200 expert questions and find that paragraph-sized passages recover the most evidence, with the gain concentrated in questions about methods.",
        sections=[
            ("1 Introduction", [
                "A question about a paper is rarely answered by the whole paper. It is answered by one paragraph, sometimes by one sentence and the table beside it. Systems that search a library therefore cut papers into passages, and the size of that cut is usually inherited from earlier systems instead of being measured.",
                "[[def|We call the unit that is embedded, indexed and returned the retrieval passage, and its length in tokens the granularity of the index.]] This paper asks how granularity changes the share of evidence a reader can recover from the first ten results.",
            ]),
            ("2 Setup", [
                "[[data|The study uses 4,200 questions written by 31 domain experts over 1,860 open-access papers in materials science, neurology and machine learning.]] Every question carries the sentences its author considered sufficient evidence.",
                "Four granularities are compared: sentences, paragraphs merged to about 180 tokens, whole sections, and whole papers. All other parts of the pipeline are fixed, including the encoder, the index and the number of results.",
            ]),
            ("3 Results", [
                "[[main|Passages of about 180 tokens reached a recall at ten of 0.81, against 0.67 for whole sections and 0.74 for single sentences.]] The difference between paragraphs and sections holds in all three fields.",
                "[[method|The advantage of paragraphs is largest for questions about methods, where recall rises by 19 points over sections.]] Questions about conclusions gain little, because conclusions are short and close to the section that contains them.",
                "TABLE",
                "Sentences lose evidence for a different reason. A sentence that begins with a pronoun or a symbol carries no trace of what it refers to, and the encoder places it far from the question.",
            ]),
            ("4 Limitations", [
                "[[limit|We did not test a second-stage reranker, which may favour longer passages because it reads the full text of each candidate.]] The questions are in English and the papers are born digital, so results on scans may differ.",
            ]),
        ],
        table=("Table 1. Recall at ten by granularity", [["Unit", "Tokens", "Recall@10", "Methods only"], ["Sentence", "27", "0.74", "0.70"], ["Paragraph", "180", "0.81", "0.83"], ["Section", "940", "0.67", "0.64"], ["Paper", "7,300", "0.41", "0.33"]]),
        summary="比较句子、段落、章节、全文四种检索粒度，发现约 180 词元的段落召回证据最多，优势集中在方法类问题上。",
        knowledge=[
            ("definition", "def", "把被编码、入索引并返回的单位称为“检索段落”，其词元长度称为索引粒度。", ["k-passage"]),
            ("data", "data", "4,200 个由 31 位领域专家撰写的问题，覆盖材料、神经病学、机器学习的 1,860 篇论文。", ["k-benchmark"]),
            ("result", "main", "约 180 词元的段落 Recall@10 为 0.81，高于章节的 0.67 和单句的 0.74。", ["k-passage", "k-recall"]),
            ("result", "method", "方法类问题受益最大，段落比章节高 19 个百分点。", ["k-passage"]),
            ("limitation", "limit", "没有测试二阶段重排；重排模型会读全文，可能更偏好长段落。", ["k-rerank"]),
        ],
    ),
    dict(
        id="p-overlap",
        title="How Much Context Does a Reviewer Need? Chunk Overlap Reconsidered",
        authors=["Irina Petrov", "Diego Alvarez"],
        year=2025, venue="Sample Workshop on Scholarly Agents", kind="conference",
        doi="10.0000/sample.2025.0042", pages_range="42-50",
        tags=["分段", "重排", "审阅"], collections=["c-retrieval", "c-review"], starred=False,
        added=12, opened=4, progress=0.0, reading="unread",
        abstract="Short passages are often recommended for scientific retrieval. We show that the recommendation reverses once a reranker reads the candidates: with reranking, passages of 512 tokens recover more evidence than passages of 180 tokens, and overlap between neighbours matters less than expected.",
        sections=[
            ("1 Motivation", [
                "Advice on passage length is mostly drawn from systems with a single retrieval stage. Current review agents work in two stages. A fast retriever proposes candidates and a slower model reads them before anything is shown to the user.",
                "We repeat a familiar comparison under this second design and ask whether the advice survives.",
            ]),
            ("2 Method", [
                "[[method|Each query first retrieves 100 candidates, which a cross-encoder then reorders by reading the question together with the full passage.]] Passages have 180, 256, 512 or 1,024 tokens, with an overlap of zero, ten or twenty-five percent.",
                "[[data|We evaluate on 1,150 review questions collected from 212 published peer reviews.]] The reviewers' own references to the paper serve as the gold evidence.",
            ]),
            ("3 Results", [
                "[[main|With a reranker, passages of 512 tokens reached a recall at ten of 0.86, compared with 0.83 for passages of 180 tokens.]] Without the reranker the order is reversed, which agrees with earlier reports.",
                "TABLE",
                "[[overlap|An overlap of ten percent recovers almost all of the benefit, and raising it to twenty-five percent adds index size without a measurable gain.]]",
                "Longer passages help the reranker because the reason a sentence matters often stands two or three sentences before it.",
            ]),
            ("4 Discussion", [
                "[[claim|The best passage length is a property of the whole pipeline and not of the text alone.]] A system that adds a reranker should measure passage length again instead of keeping the old value.",
                "[[limit|Our questions come from reviews in a single field, computational linguistics, and the effect may be smaller elsewhere.]]",
            ]),
        ],
        table=("Table 1. Recall at ten with and without reranking", [["Tokens", "No reranker", "Reranker"], ["180", "0.80", "0.83"], ["256", "0.78", "0.85"], ["512", "0.72", "0.86"], ["1,024", "0.63", "0.81"]]),
        summary="加入重排后结论反转：512 词元的段落优于 180 词元；重叠 10% 就够，再加只会撑大索引。",
        knowledge=[
            ("method", "method", "先召回 100 个候选，再由交叉编码器连同问题一起通读重排。", ["k-rerank"]),
            ("data", "data", "1,150 个审稿问题，来自 212 份公开的同行评议。", ["k-benchmark", "k-peer-review"]),
            ("result", "main", "有重排时，512 词元段落 Recall@10 为 0.86，高于 180 词元的 0.83。", ["k-passage", "k-rerank", "k-recall"]),
            ("result", "overlap", "重叠 10% 已拿到几乎全部收益，25% 只增加索引体积。", ["k-passage"]),
            ("limitation", "limit", "问题只来自计算语言学一个领域，别处效果可能更小。", ["k-benchmark"]),
        ],
    ),
    dict(
        id="p-layout",
        title="Layout-Aware Segmentation Improves Retrieval from Two-Column Papers",
        authors=["Rania Haddad", "Eero Virtanen"],
        year=2025, venue="Sample Journal of Document Engineering", kind="article",
        doi="10.0000/sample.2025.0209", pages_range="209-223", volume="18", issue="3",
        tags=["版面分析", "PDF 解析"], collections=["c-parsing"], starred=True,
        added=9, opened=0, progress=0.35, reading="reading",
        abstract="Plain text extraction reads two-column pages in the wrong order more often than is assumed. We measure the damage this does to retrieval and show that segmenting the page by layout before cutting passages restores most of the lost evidence.",
        sections=[
            ("1 Introduction", [
                "Most scientific papers are printed in two columns. An extractor that reads straight across the page joins the left half of one argument to the right half of another, and the result still looks like text. The error is silent, which is why it survives in many pipelines.",
            ]),
            ("2 Measuring the damage", [
                "[[rate|Plain extraction merged lines from both columns on 23 percent of the pages in our sample of 9,400 pages.]] Pages with a figure spanning both columns were affected twice as often.",
                "[[effect|Every merged page lowers the chance that its evidence is found, and recall on affected pages falls from 0.79 to 0.52.]]",
            ]),
            ("3 Layout-aware segmentation", [
                "[[method|The page is first divided into blocks by a small detection model, the blocks are put in reading order, and passages are only cut inside a block.]] Captions and footnotes become passages of their own and keep a link to the figure they describe.",
                "TABLE",
                "[[main|Segmenting by layout raised recall at ten on two-column papers by 9 points, from 0.72 to 0.81.]] The detection model adds 40 milliseconds per page on a laptop processor.",
            ]),
            ("4 Where it does not help", [
                "[[single|On single-column papers the difference was below one point and not significant.]] A pipeline may therefore skip the detector when a page has one column, which is cheap to test.",
                "[[limit|Scanned pages were excluded, and rotated tables are still read in the wrong order.]]",
            ]),
        ],
        table=("Table 1. Recall at ten by page type", [["Pages", "Plain", "Layout-aware"], ["Two columns", "0.72", "0.81"], ["One column", "0.80", "0.80"], ["With wide figure", "0.61", "0.78"]]),
        summary="普通抽取会在 23% 的双栏页面上串行；先按版面切块再分段，双栏论文召回率提高 9 个百分点，单栏无差别。",
        knowledge=[
            ("problem", "rate", "9,400 页样本中，23% 的页面被普通抽取把左右两栏串成一行。", ["k-layout"]),
            ("result", "effect", "串栏页面的召回率从 0.79 掉到 0.52。", ["k-layout", "k-recall"]),
            ("method", "method", "先用小检测模型切块并排好阅读顺序，只在块内分段；图注与脚注单独成段。", ["k-layout", "k-passage"]),
            ("result", "main", "双栏论文 Recall@10 从 0.72 升到 0.81。", ["k-layout", "k-recall"]),
            ("result", "single", "单栏论文差别不到 1 个百分点，不显著。", ["k-layout"]),
            ("limitation", "limit", "未覆盖扫描件；旋转的表格仍会读错顺序。", ["k-layout", "k-table"]),
        ],
    ),
    dict(
        id="p-hybrid",
        title="Hybrid Sparse-Dense Retrieval for Technical Vocabulary",
        authors=["Camille Moreau", "Arjun Chandra", "Ngozi Eze"],
        year=2023, venue="Sample Conference on Information Access", kind="conference",
        doi="10.0000/sample.2023.0311", pages_range="311-320",
        tags=["混合检索", "稀有词"], collections=["c-retrieval"], starred=False,
        added=40, opened=6, progress=1.0, reading="read",
        abstract="Dense retrievers generalise across wording but lose rare technical terms. We quantify the loss on chemical names, gene symbols and model identifiers and show that a simple fusion with a sparse index removes most of it at little cost.",
        sections=[
            ("1 Introduction", [
                "Scientific vocabulary has a long tail. A catalyst, a cell line or a benchmark may be named in a handful of papers, and that name is often the only thing a reader remembers. This is where a dense encoder is weakest, because it has seen the name too seldom to place it well.",
            ]),
            ("2 Experiment", [
                "[[data|We split 6,000 queries by the document frequency of their rarest term and call the lowest fifth rare-term queries.]] A sparse index, a dense index and a fusion of both answer every query.",
                "[[method|The fusion adds the reciprocal ranks of the two result lists and needs no training and no score calibration.]]",
            ]),
            ("3 Results", [
                "[[rare|On rare-term queries the sparse index outperformed the dense one by 14 points of recall at ten.]] On paraphrased queries the order is reversed by a similar margin.",
                "TABLE",
                "[[main|The fused ranking was the best or tied for best in every group and reached 0.84 recall at ten overall.]]",
                "The cost is a second index of about one tenth the size of the vectors, and two milliseconds per query.",
            ]),
            ("4 Limits of fusion", [
                "[[limit|Fusion cannot recover a passage that neither list contains, which happens when a term is spelled differently in query and paper.]] Normalising units and chemical names before indexing reduced such cases by a third.",
            ]),
        ],
        table=("Table 1. Recall at ten by query group", [["Queries", "Sparse", "Dense", "Fused"], ["Rare term", "0.79", "0.65", "0.81"], ["Paraphrase", "0.66", "0.82", "0.83"], ["All", "0.73", "0.78", "0.84"]]),
        summary="稠密检索会丢稀有术语：稀有词查询上稀疏索引高 14 个百分点；倒数排名融合在所有分组都最好或并列最好。",
        knowledge=[
            ("data", "data", "6,000 个查询按最稀有词的文档频率分组，最低五分之一为“稀有词查询”。", ["k-benchmark"]),
            ("method", "method", "把两个结果列表的倒数排名相加，不需要训练也不需要校准分数。", ["k-hybrid"]),
            ("result", "rare", "稀有词查询上，稀疏索引的 Recall@10 比稠密索引高 14 个百分点。", ["k-dense", "k-sparse", "k-recall"]),
            ("result", "main", "融合排名总体 Recall@10 达到 0.84，在每组都是最好或并列最好。", ["k-hybrid", "k-recall"]),
            ("limitation", "limit", "两个列表都没召回的段落融合也救不回来，常见于拼写不一致。", ["k-hybrid"]),
        ],
    ),
    dict(
        id="p-polarity",
        title="When Do Dense Retrievers Fail on Scientific Claims?",
        authors=["Kwame Osei", "Astrid Lindqvist"],
        year=2024, venue="Sample Findings in Language Technology", kind="conference",
        doi="10.0000/sample.2024.0533", pages_range="533-545",
        tags=["论断核查", "否定", "稠密检索"], collections=["c-retrieval", "c-review"], starred=True,
        added=18, opened=2, progress=0.18, reading="reading",
        abstract="A retriever that serves claim verification must find evidence for and against. We show that dense retrievers rank both almost identically and give no hint which is which, and that readers are misled when the difference is not made visible.",
        sections=[
            ("1 Introduction", [
                "Two sentences that say the opposite usually share almost every word. For an encoder trained on topical similarity they are near neighbours. That is useful for collecting evidence and dangerous for judging it.",
            ]),
            ("2 Polarity test", [
                "[[method|We rewrote 1,900 claims into their negation and compared the ranking of the same passages for both versions.]] A retriever that is sensitive to polarity should rank them differently.",
                "[[main|Across six dense retrievers, 38 percent of the passages in the top five contradicted the claim they were retrieved for.]] The similarity scores of supporting and contradicting passages differed by less than 0.02 on average.",
                "TABLE",
            ]),
            ("3 Effect on readers", [
                "[[reader|Readers who saw the results without a stance label accepted a contradicted claim in 31 percent of cases, against 12 percent with a label.]]",
                "[[claim|Retrieval alone does not verify a claim, and a separate step has to decide whether a passage supports or contradicts it.]]",
            ]),
            ("4 Limitations", [
                "[[limit|The negated claims were written by hand and are cleaner than the hedged statements found in real papers.]] We expect the effect to be larger in practice.",
            ]),
        ],
        table=("Table 1. Share of contradicting passages in the top five", [["Retriever family", "Contradicting", "Score gap"], ["General encoders", "41%", "0.011"], ["Scientific encoders", "36%", "0.018"], ["Instruction-tuned", "37%", "0.016"]]),
        summary="稠密检索分不清支持与反驳：前五条结果里 38% 其实与论断相矛盾，必须单独做立场判断。",
        knowledge=[
            ("method", "method", "把 1,900 条论断改写成否定句，比较同一批段落在两个版本下的排名。", ["k-stance", "k-dense"]),
            ("result", "main", "六个稠密检索器的前五条结果中，38% 的段落与论断相矛盾。", ["k-dense", "k-stance"]),
            ("result", "reader", "没有立场标注时，读者有 31% 会接受被反驳的论断；有标注时为 12%。", ["k-stance"]),
            ("result", "claim", "只靠检索不能核实论断，需要单独判断段落是支持还是反驳。", ["k-stance", "k-verification"]),
            ("limitation", "limit", "否定句为人工改写，比真实论文里的含糊表述更干净。", ["k-stance"]),
        ],
    ),
    dict(
        id="p-citation",
        title="Citation Graphs as a Prior for Literature Retrieval",
        authors=["Haruto Tanaka", "Petra Novak", "Lucia Reyes"],
        year=2022, venue="Sample Journal of Scholarly Data", kind="article",
        doi="10.0000/sample.2022.0078", pages_range="78-94", volume="11", issue="2",
        tags=["引文图谱", "文献检索"], collections=["c-retrieval"], starred=False,
        added=58, opened=15, progress=1.0, reading="read",
        abstract="Papers cite what they build on, and those links can guide retrieval. We add a citation prior to a text retriever and study when it helps. The prior improves broad topical searches and harms searches for recent work.",
        sections=[
            ("1 Introduction", [
                "A reader who finds one good paper follows its references. Retrieval systems rarely do the same. We describe a prior that raises a candidate when it is cited by, or cites, other candidates of the same query.",
            ]),
            ("2 The prior", [
                "[[method|The score of a paper is multiplied by a factor that grows with the number of citation links it has to the other top candidates.]] The factor is bounded, so a famous paper cannot win on links alone.",
            ]),
            ("3 Results", [
                "[[main|For broad topical queries the prior raised recall at fifty from 0.71 to 0.79.]] Narrow queries, which name a method or a dataset, did not change.",
                "TABLE",
                "[[recent|For papers published within the last twelve months the prior lowered recall by 6 points, because new work has few incoming links.]]",
                "Switching the prior off for recent papers removes the loss and keeps the gain, at the price of one more parameter.",
            ]),
            ("4 Conclusion", [
                "[[claim|Citation links are a useful prior for surveying a field and a harmful one for tracking its newest results.]]",
                "[[limit|The graph covers a single publisher, so links to preprints are missing.]]",
            ]),
        ],
        table=("Table 1. Recall at fifty", [["Query type", "Text only", "With prior"], ["Broad topic", "0.71", "0.79"], ["Named method", "0.83", "0.83"], ["Last 12 months", "0.68", "0.62"]]),
        summary="引文先验能提高综述式检索（0.71→0.79），但会拖累近一年的新论文（降 6 个百分点）。",
        knowledge=[
            ("method", "method", "论文得分乘以一个系数，系数随它与其他候选之间的引文连接数增长，并设上限。", ["k-citation"]),
            ("result", "main", "宽泛主题查询的 Recall@50 从 0.71 提高到 0.79。", ["k-citation", "k-recall"]),
            ("result", "recent", "近 12 个月的论文召回率下降 6 个百分点，因为新论文被引少。", ["k-citation"]),
            ("result", "claim", "引文连接适合综览领域，不适合追踪最新成果。", ["k-citation"]),
            ("limitation", "limit", "引文图只覆盖一家出版社，缺少到预印本的连接。", ["k-citation"]),
        ],
    ),
]
