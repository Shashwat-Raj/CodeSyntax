🔍
/*
Purpose
-------
Produce MTD Net Opens and PIT Pending by Segment / Sub-Segment / Job Title
for 01-Aug-2026 through 06-Aug-2026, aligned as closely as possible to
Workload.sql and Segment_Jobtitle.sql.

Important source logic
---------------------
1) Non-Injury Net Opens: FC_FIN_INC_CLT_DAY.CLMT_INC_DAY_ORIGL_OPEN_QTY,
   using the Auto physical-damage exposure categories from Workload.sql.
2) Property Net Opens: FC_FIN_INC_CLT_DAY.CLMT_INC_DAY_ORIGL_OPEN_QTY,
   using the HOM / PHYD filter from PROP_COV_CLMT in Workload.sql.
3) Injury Net Opens: distinct current-as-of-06-Aug exposure keys whose
   XPO_ORIGL_OPEN_DT falls in the MTD window and whose XPO_STAT_DC <> 'VOID',
   matching ORIG_OPEN / INJURY_OPEN in Workload.sql.
4) Non-Injury and Property Pending: PIT XPO_PND_QTY from FC_LOSS_EXPOSURE_PEND_DAY.
5) Injury Pending: distinct XPO_PEND_IND = 'Y' exposure keys from the
   06-Aug exposure snapshot, matching TPI_PEND / Injury_Pend in Workload.sql.
6) NET_OPENS_EVENT_MTD and the *_ALT pending columns are reconciliation
   alternatives based on Segment_Jobtitle.sql / daily pending snapshots.

Forecasts are hard-coded from the supplied 06-Aug-2026 PowerPoint screenshots.
They are row-level forecasts, not forecast model outputs.
*/

WITH
PARAMS AS (
    SELECT
        TO_DATE('2026-08-01') AS MTD_START,
        TO_DATE('2026-08-06') AS ASOFDATE
),

/* Recreate Workload.sql's exposure snapshot as of the requested PIT date. */
EXPO_VERSIONS AS (
    SELECT
        E.*,
        MAX(E.LOSS_XPO_VER_SEQ_NR) OVER (
            PARTITION BY E.LOSS_EXPOSURE_SK
        ) AS ZZ_MAX_SEQ_CUR,
        MAX(IFF(E.LOSS_XPO_VER_SEQ_NR IS NULL, 1, 0)) OVER (
            PARTITION BY E.LOSS_EXPOSURE_SK
        ) AS ZZ_NULL_SEQ_CUR
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
    CROSS JOIN PARAMS P
    WHERE TO_DATE(E.FACT_EFFECTIVE_DT) <= P.ASOFDATE
),

EXPO_ASOF AS (
    SELECT * EXCLUDE (ZZ_MAX_SEQ_CUR, ZZ_NULL_SEQ_CUR)
    FROM EXPO_VERSIONS
    WHERE (ZZ_NULL_SEQ_CUR = 1 AND LOSS_XPO_VER_SEQ_NR IS NULL)
       OR (ZZ_NULL_SEQ_CUR = 0 AND LOSS_XPO_VER_SEQ_NR = ZZ_MAX_SEQ_CUR)
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY LOSS_EXPOSURE_SK
        ORDER BY LOSS_XPO_VER_SEQ_NR DESC
    ) = 1
),

/* PIT employee roster: the worker record valid on 06-Aug-2026. */
WORKER_PIT_RAW AS (
    SELECT
        P.ASOFDATE,
        W.WORKER_PARTY_ID,
        W.JOB_TITLE_DC,
        W.COST_CENTER_L11_TXT,
        W.COST_CENTER_L12_TXT,
        W.COST_CENTER_NM,
        W.ORGANIZATION_UNIT_CD,
        W.ORGANIZATION_UNIT_NM,
        W.MANAGEMENT_CATEGORY_CD,
        W.VALID_FROM_TS,
        W.VALID_TO_TS
    FROM PARAMS P
    INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT W
        ON P.ASOFDATE >= TO_DATE(W.VALID_FROM_TS)
       AND P.ASOFDATE <  TO_DATE(W.VALID_TO_TS)
    WHERE W.MANAGEMENT_CATEGORY_CD = 'Individual Contributor'
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY W.WORKER_PARTY_ID
        ORDER BY W.VALID_FROM_TS DESC
    ) = 1
),

/* First classify the employee's top-level segment. */
WORKER_SEGMENT AS (
    SELECT
        W.*,
        CASE
            WHEN W.JOB_TITLE_DC IN (
                'Injury Adjuster',
                'Sr. Injury Adjuster',
                'Injury Examiner'
            ) THEN 'Injury'

            WHEN W.COST_CENTER_L11_TXT IN (
                'Property Express Teams',
                'Property Core',
                'Property Complex',
                'Property Claims Catastrophe'
            )
              OR W.JOB_TITLE_DC ILIKE '%Property%'
              OR W.JOB_TITLE_DC ILIKE '%Large Loss%'
                THEN 'Property'

            WHEN W.JOB_TITLE_DC ILIKE '%Auto Adjuster%'
              OR W.JOB_TITLE_DC = 'Theft and Fire Adjuster'
              OR W.COST_CENTER_L11_TXT IN (
                    'Auto Non Injury',
                    'Claims Auto Express',
                    'Claims Auto Core',
                    'Claims Auto Complex',
                    'Auto Claims Catastrophe',
                    'ATF',
                    'Glass and Roadside'
                 )
              OR (
                    UPPER(COALESCE(W.COST_CENTER_L11_TXT, '')) IN ('INSIDE OPERATIONS', 'GLASS AND ROADSIDE')
                    AND W.COST_CENTER_NM ILIKE '%GLASS AND ROADSIDE%'
                 )
              OR W.ORGANIZATION_UNIT_NM ILIKE '%GLASS AND ROADSIDE%'
                THEN 'Non-Injury'
            ELSE NULL
        END AS SEGMENT
    FROM WORKER_PIT_RAW W
),

/* Sub-segment rules are adapted from the Segment CASE in Segment_Jobtitle.sql.
   Glass & Roadside is deliberately tested before Associate Auto Adjuster so
   that it does not collapse into Express. */
WORKER_SUBSEGMENT AS (
    SELECT
        W.*,
        CASE
            WHEN SEGMENT = 'Property' THEN
                CASE
                    WHEN COST_CENTER_L11_TXT = 'Property Claims Catastrophe' THEN 'DCT'
                    WHEN COST_CENTER_L11_TXT = 'Property Express Teams' THEN 'Express'
                    WHEN COST_CENTER_L11_TXT = 'Property Core' THEN 'Core'
                    WHEN COST_CENTER_L11_TXT = 'Property Complex' THEN 'Complex'
                    ELSE 'Unmapped Property'
                END

            WHEN SEGMENT = 'Non-Injury' THEN
                CASE
                    WHEN COST_CENTER_L11_TXT = 'ATF'
                      OR ORGANIZATION_UNIT_CD = '26310'
                      OR JOB_TITLE_DC = 'Theft and Fire Adjuster'
                        THEN 'ATF'
                    WHEN COST_CENTER_L11_TXT ILIKE '%GLASS AND ROADSIDE%'
                      OR COST_CENTER_NM ILIKE '%GLASS AND ROADSIDE%'
                      OR ORGANIZATION_UNIT_NM ILIKE '%GLASS AND ROADSIDE%'
                        THEN 'Glass & Roadside'
                    WHEN JOB_TITLE_DC ILIKE '%Associate Auto Adjuster%'
                      OR COST_CENTER_L11_TXT ILIKE 'Claims Auto Express%'
                      OR ORGANIZATION_UNIT_NM ILIKE 'Auto Claims Express%'
                      OR ORGANIZATION_UNIT_NM ILIKE '% OVERNIGHT %'
                        THEN 'Express'
                    WHEN JOB_TITLE_DC = 'Sr. Auto Adjuster'
                      OR COST_CENTER_L11_TXT = 'Claims Auto Complex'
                      OR ORGANIZATION_UNIT_NM ILIKE 'Auto Claims Complex%'
                        THEN 'Complex'
                    WHEN JOB_TITLE_DC ILIKE 'Auto Adjuster%'
                      OR COST_CENTER_L11_TXT = 'Claims Auto Core'
                        THEN 'Core'
                    ELSE 'Unmapped Non-Injury'
                END

            WHEN SEGMENT = 'Injury' THEN
                CASE
                    WHEN JOB_TITLE_DC = 'Injury Examiner'
                        THEN 'Examiner'
                    WHEN UPPER(COALESCE(COST_CENTER_L12_TXT, '')) ILIKE ANY ('%1P%', '%1ST%')
                        THEN 'First Party Injury'
                    WHEN ORGANIZATION_UNIT_NM ILIKE '%EARLY SETTLEMENT%'
                      OR (
                          COST_CENTER_L11_TXT = 'Auto Injury'
                          AND UPPER(COALESCE(COST_CENTER_L12_TXT, '')) ILIKE ANY ('%3P%', '%3RD%')
                          AND JOB_TITLE_DC = 'Injury Adjuster'
                      )
                        THEN 'Early Settle'
                    WHEN ORGANIZATION_UNIT_NM ILIKE '%ATTORNEY%'
                      OR (
                          COST_CENTER_L11_TXT = 'Auto Injury'
                          AND UPPER(COALESCE(COST_CENTER_L12_TXT, '')) ILIKE ANY ('%3P%', '%3RD%')
                          AND JOB_TITLE_DC = 'Sr. Injury Adjuster'
                      )
                        THEN 'Attorney Rep'
                    WHEN JOB_TITLE_DC = 'Sr. Injury Adjuster' THEN 'Attorney Rep'
                    WHEN JOB_TITLE_DC = 'Injury Adjuster' THEN 'Early Settle'
                    ELSE 'Unmapped Injury'
                END
            ELSE 'Unmapped'
        END AS BASE_SUB_SEGMENT
    FROM WORKER_SEGMENT W
),

/* Normalize to the short labels visible in the PowerPoint table. */
WORKER_ROLE AS (
    SELECT
        W.*,
        CASE
            WHEN SEGMENT = 'Non-Injury' AND JOB_TITLE_DC ILIKE '%Associate Auto Adjuster%'
                THEN 'Assoc. Auto Adjuster'
            WHEN SEGMENT = 'Non-Injury' AND JOB_TITLE_DC ILIKE 'Auto Adjuster%'
                THEN 'Auto Adjuster'
            WHEN SEGMENT = 'Non-Injury' AND JOB_TITLE_DC = 'Sr. Auto Adjuster'
                THEN 'Sr. Auto Adjuster'
            WHEN SEGMENT = 'Non-Injury' AND JOB_TITLE_DC = 'Theft and Fire Adjuster'
                THEN 'Theft and Fire Adjuster'

            WHEN SEGMENT = 'Property' AND (
                JOB_TITLE_DC ILIKE '%PTT%'
                OR JOB_TITLE_DC ILIKE '%Technical Trainer%'
            ) THEN 'PTT'
            WHEN SEGMENT = 'Property' AND JOB_TITLE_DC ILIKE '%Associate Property Adjuster%'
                THEN 'APA'
            WHEN SEGMENT = 'Property' AND JOB_TITLE_DC ILIKE '%Property General Adjuster%'
                THEN 'GA'
            WHEN SEGMENT = 'Property' AND JOB_TITLE_DC ILIKE '%Large Loss%'
                THEN 'LL'
            WHEN SEGMENT = 'Property' AND JOB_TITLE_DC ILIKE '%Sr.%Property Adjuster%'
                THEN 'SPA'
            WHEN SEGMENT = 'Property' AND JOB_TITLE_DC ILIKE '%Property Adjuster Specialist%'
                 AND BASE_SUB_SEGMENT = 'DCT'
                THEN 'DCT PAS'
            WHEN SEGMENT = 'Property' AND JOB_TITLE_DC ILIKE '%Property Adjuster Specialist%'
                 AND (
                     JOB_TITLE_DC ILIKE '%NII%'
                     OR UPPER(COALESCE(COST_CENTER_L12_TXT, '')) ILIKE '%NII%'
                     OR BASE_SUB_SEGMENT = 'Core'
                 )
                THEN 'PAS-NII'
            WHEN SEGMENT = 'Property' AND JOB_TITLE_DC ILIKE '%Property Adjuster Specialist%'
                THEN 'PAS'
            WHEN SEGMENT = 'Property' AND JOB_TITLE_DC ILIKE '%Property Adjuster%'
                 AND BASE_SUB_SEGMENT = 'DCT'
                THEN 'DCT PA'
            WHEN SEGMENT = 'Property' AND JOB_TITLE_DC ILIKE '%Property Adjuster%'
                THEN 'PA'

            WHEN SEGMENT = 'Injury' THEN JOB_TITLE_DC
            ELSE JOB_TITLE_DC
        END AS JOB_TITLE
    FROM WORKER_SUBSEGMENT W
),

/* Financial-day MTD opens for Auto non-injury and Homeowners property.
   Employee assignment is taken from the exposure snapshot valid as of 06-Aug.
*/
OPEN_FINANCIAL_BY_EXPOSURE AS (
    SELECT
        CASE
            WHEN INC.PNC_LINE_OF_BUS_DC = 'AUT' THEN 'Non-Injury'
            WHEN INC.PNC_LINE_OF_BUS_DC = 'HOM' THEN 'Property'
        END AS FACT_SEGMENT,
        INC.LOSS_EXPOSURE_SK,
        SUM(INC.CLMT_INC_DAY_ORIGL_OPEN_QTY) AS OPEN_QTY
    FROM PPNCCWH.CWH_FINANCIALS.FC_FIN_INC_CLT_DAY INC
    INNER JOIN EXPO_ASOF E
        ON INC.LOSS_EXPOSURE_SK = E.LOSS_EXPOSURE_SK
    INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS L
        ON INC.PNC_LOSS_SK = L.PNC_LOSS_SK
       AND L.CUR_VER_IND = 'Y'
    CROSS JOIN PARAMS P
    WHERE TO_DATE(INC.FIN_PRCS_CYCLE_DT) BETWEEN P.MTD_START AND P.ASOFDATE
      AND L.CAT_IND = 'N'
      AND (
            (
                INC.PNC_LINE_OF_BUS_DC = 'AUT'
                AND COALESCE(INC.ACTR_COV_DC, '') <> 'DWG'
                AND E.CLM_GRP_LEV_5_DC IN ('COLL', 'COMP X GLASS', 'PD', 'UMPD', 'RR')
            )
            OR
            (
                INC.PNC_LINE_OF_BUS_DC = 'HOM'
                AND INC.STD_COV_CTGY_DC IN ('PHYDEQ', 'PHYDAO', 'PHYDFR')
            )
          )
    GROUP BY 1, 2
),

/* Injury MTD opens follow ORIG_OPEN / INJURY_OPEN in Workload.sql. */
OPEN_INJURY_BY_EXPOSURE AS (
    SELECT
        'Injury' AS FACT_SEGMENT,
        E.LOSS_EXPOSURE_SK,
        1 AS OPEN_QTY
    FROM EXPO_ASOF E
    CROSS JOIN PARAMS P
    WHERE E.CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
      AND TO_DATE(E.XPO_ORIGL_OPEN_DT) BETWEEN P.MTD_START AND P.ASOFDATE
      AND E.XPO_STAT_DC <> 'VOID'
),

OPEN_BY_EXPOSURE AS (
    SELECT FACT_SEGMENT, LOSS_EXPOSURE_SK, OPEN_QTY
    FROM OPEN_FINANCIAL_BY_EXPOSURE

    UNION ALL

    SELECT FACT_SEGMENT, LOSS_EXPOSURE_SK, OPEN_QTY
    FROM OPEN_INJURY_BY_EXPOSURE
),

OPEN_DETAIL AS (
    SELECT
        O.FACT_SEGMENT,
        O.LOSS_EXPOSURE_SK,
        RIGHT(UPPER(E.XPO_OWN_EMP_NR), 5) AS WORKER_PARTY_ID,
        E.CLM_GRP_LEV_5_DC,
        O.OPEN_QTY
    FROM OPEN_BY_EXPOSURE O
    INNER JOIN EXPO_ASOF E
        ON O.LOSS_EXPOSURE_SK = E.LOSS_EXPOSURE_SK
),

OPEN_ROLE AS (
    SELECT
        W.SEGMENT,
        CASE
            WHEN W.SEGMENT = 'Injury' AND O.CLM_GRP_LEV_5_DC = 'UMBI' THEN 'UMBI'
            ELSE W.BASE_SUB_SEGMENT
        END AS SUB_SEGMENT,
        W.JOB_TITLE,
        SUM(O.OPEN_QTY) AS NET_OPENS_MTD
    FROM OPEN_DETAIL O
    INNER JOIN WORKER_ROLE W
        ON O.WORKER_PARTY_ID = W.WORKER_PARTY_ID
       AND O.FACT_SEGMENT = W.SEGMENT
    WHERE W.SEGMENT IS NOT NULL
    GROUP BY 1, 2, 3
),

/* Pending-day snapshot. For Non-Injury and Property this follows the
   FC_LOSS_EXPOSURE_PEND_DAY quantity logic used by Workload.sql. Injury is
   retained here as a reconciliation alternative; the primary Injury Pending
   below uses the distinct-exposure PIT logic from TPI_PEND / Injury_Pend.
*/
PENDING_DAY_DETAIL AS (
    SELECT
        CASE
            WHEN L.PNC_LINE_OF_BUS_DC = 'PERSONAL AUTO'
             AND E.CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
                THEN 'Injury'
            WHEN L.PNC_LINE_OF_BUS_DC = 'PERSONAL AUTO'
             AND E.CLM_GRP_LEV_5_DC IN ('COLL', 'COMP X GLASS', 'PD', 'UMPD', 'RR')
             AND L.CAT_IND = 'N'
             AND L.LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
                THEN 'Non-Injury'
            WHEN L.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO')
                THEN 'Property'
        END AS FACT_SEGMENT,
        E.LOSS_EXPOSURE_SK,
        RIGHT(UPPER(E.XPO_OWN_EMP_NR), 5) AS WORKER_PARTY_ID,
        E.CLM_GRP_LEV_5_DC,
        SUM(P.XPO_PND_QTY) AS PENDING_QTY
    FROM PPNCCWH.CWH_CLAIMS.FC_LOSS_EXPOSURE_PEND_DAY P
    INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
        ON E.LOSS_EXPOSURE_VER_SK = P.LOSS_EXPOSURE_VER_SK
       AND E.XPO_DEL_REC_IND = 'N'
    INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS L
        ON L.LOSS_VER_SK = P.LOSS_VER_SK
    CROSS JOIN PARAMS PAR
    WHERE TO_DATE(P.AS_OF_DT) = PAR.ASOFDATE
      AND (
            /* Injury PIT pending is derived from EXPO_ASOF below; this is its
               daily-quantity alternative only. */
            (L.PNC_LINE_OF_BUS_DC = 'PERSONAL AUTO'
             AND E.CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
             AND E.XPO_DEL_REC_IND = 'N'
             AND L.LOSS_STATUS_DC NOT IN ('DELETE'))
            OR
            /* This branch mirrors PENDING_xinj's Auto non-injury filters. */
            (L.PNC_LINE_OF_BUS_DC = 'PERSONAL AUTO'
             AND E.CLM_GRP_LEV_5_DC IN ('COLL', 'COMP X GLASS', 'PD', 'UMPD', 'RR')
             AND L.CAT_IND = 'N'
             AND L.LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
             AND E.XPO_DEL_REC_IND = 'N'
             AND L.LOSS_STATUS_DC NOT IN ('DELETE'))
            OR
            /* Property mirrors Workload.sql's PEND CTE, which does not apply
               the Auto delete/CAT/state-side filters to the PROP branch. */
            (L.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO'))
          )
    GROUP BY 1, 2, 3, 4
),

PENDING_DAY_ROLE AS (
    SELECT
        W.SEGMENT,
        CASE
            WHEN W.SEGMENT = 'Injury' AND P.CLM_GRP_LEV_5_DC = 'UMBI' THEN 'UMBI'
            ELSE W.BASE_SUB_SEGMENT
        END AS SUB_SEGMENT,
        W.JOB_TITLE,
        SUM(P.PENDING_QTY) AS PENDING_DAY_QTY,
        COUNT(DISTINCT P.LOSS_EXPOSURE_SK) AS PENDING_DISTINCT_EXPOSURES
    FROM PENDING_DAY_DETAIL P
    INNER JOIN WORKER_ROLE W
        ON P.WORKER_PARTY_ID = W.WORKER_PARTY_ID
       AND P.FACT_SEGMENT = W.SEGMENT
    WHERE W.SEGMENT IS NOT NULL
    GROUP BY 1, 2, 3
),

/* Exact Injury Pending logic from Workload.sql: point-in-time exposure flag. */
PENDING_INJURY_PIT_ROLE AS (
    SELECT
        W.SEGMENT,
        CASE
            WHEN E.CLM_GRP_LEV_5_DC = 'UMBI' THEN 'UMBI'
            ELSE W.BASE_SUB_SEGMENT
        END AS SUB_SEGMENT,
        W.JOB_TITLE,
        COUNT(DISTINCT E.LOSS_EXPOSURE_SK) AS PENDING_PIT_COUNT
    FROM EXPO_ASOF E
    INNER JOIN WORKER_ROLE W
        ON RIGHT(UPPER(E.XPO_OWN_EMP_NR), 5) = W.WORKER_PARTY_ID
       AND W.SEGMENT = 'Injury'
    WHERE E.XPO_PEND_IND = 'Y'
      AND E.CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
    GROUP BY 1, 2, 3
),

PENDING_KEYS AS (
    SELECT SEGMENT, SUB_SEGMENT, JOB_TITLE FROM PENDING_DAY_ROLE
    UNION
    SELECT SEGMENT, SUB_SEGMENT, JOB_TITLE FROM PENDING_INJURY_PIT_ROLE
),

PENDING_ROLE AS (
    SELECT
        K.SEGMENT,
        K.SUB_SEGMENT,
        K.JOB_TITLE,
        CASE
            WHEN K.SEGMENT = 'Injury' THEN COALESCE(I.PENDING_PIT_COUNT, 0)
            ELSE COALESCE(D.PENDING_DAY_QTY, 0)
        END AS PENDING,
        D.PENDING_DAY_QTY AS PENDING_DAY_QTY_ALT,
        D.PENDING_DISTINCT_EXPOSURES AS PENDING_DISTINCT_ALT,
        I.PENDING_PIT_COUNT AS PENDING_INJURY_PIT_ALT
    FROM PENDING_KEYS K
    LEFT JOIN PENDING_DAY_ROLE D
        ON K.SEGMENT = D.SEGMENT
       AND K.SUB_SEGMENT = D.SUB_SEGMENT
       AND K.JOB_TITLE = D.JOB_TITLE
    LEFT JOIN PENDING_INJURY_PIT_ROLE I
        ON K.SEGMENT = I.SEGMENT
       AND K.SUB_SEGMENT = I.SUB_SEGMENT
       AND K.JOB_TITLE = I.JOB_TITLE
),

/* Alternative opening logic from Segment_Jobtitle.sql's EXPOSURES_PRE:
   Original opens + transfer-ins - transfer-outs, attributed to the exposure
   owner / previous owner on the event rows. */
EXPOSURE_EVENTS AS (
    SELECT
        E.FACT_EFFECTIVE_DT AS EVENT_DT,
        E.LOSS_EXPOSURE_SK,
        E.PNC_LOSS_SK,
        RIGHT(UPPER(E.XPO_OWN_EMP_NR), 5) AS WORKER_PARTY_ID,
        E.CLM_GRP_LEV_5_DC,
        E.XPO_ORIGL_OPEN_QTY AS ORIG_OPENS,
        E.XPO_EMP_TRNF_QTY AS TRANSFER_INS,
        0 AS TRANSFER_OUTS
    FROM PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE E
    INNER JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE EC
        ON E.LOSS_EXPOSURE_SK = EC.LOSS_EXPOSURE_SK
       AND EC.CUR_VER_IND = 'Y'
       AND EC.XPO_HNDL_STAT_DC <> 'IDENTIFIED IN ERROR'
    CROSS JOIN PARAMS P
    WHERE TO_DATE(E.FACT_EFFECTIVE_DT) BETWEEN P.MTD_START AND P.ASOFDATE
      AND (
            E.XPO_ORIGL_OPEN_QTY > 0
         OR E.XPO_ORIGL_CLS_QTY > 0
         OR E.XPO_EMP_TRNF_QTY > 0
         OR E.XPO_REOP_QTY > 0
         OR E.XPO_RECL_QTY > 0
         OR E.XPO_DEL_QTY > 0
          )
      AND EC.XPO_ORIGL_OPEN_DT <> '1800-01-01'

    UNION ALL

    SELECT
        E.FACT_EFFECTIVE_DT AS EVENT_DT,
        E.LOSS_EXPOSURE_SK,
        E.PNC_LOSS_SK,
        RIGHT(UPPER(E.XPO_PRV_OWNR_EMP_NR), 5) AS WORKER_PARTY_ID,
        E.CLM_GRP_LEV_5_DC,
        0 AS ORIG_OPENS,
        0 AS TRANSFER_INS,
        1 AS TRANSFER_OUTS
    FROM PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE E
    INNER JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE EC
        ON E.LOSS_EXPOSURE_SK = EC.LOSS_EXPOSURE_SK
       AND EC.CUR_VER_IND = 'Y'
       AND EC.XPO_HNDL_STAT_DC <> 'IDENTIFIED IN ERROR'
    CROSS JOIN PARAMS P
    WHERE TO_DATE(E.FACT_EFFECTIVE_DT) BETWEEN P.MTD_START AND P.ASOFDATE
      AND E.XPO_EMP_TRNF_QTY > 0
      AND EC.XPO_ORIGL_OPEN_DT <> '1800-01-01'
),

EVENT_OPEN_ROLE AS (
    SELECT
        W.SEGMENT,
        CASE
            WHEN W.SEGMENT = 'Injury' AND E.CLM_GRP_LEV_5_DC = 'UMBI' THEN 'UMBI'
            ELSE W.BASE_SUB_SEGMENT
        END AS SUB_SEGMENT,
        W.JOB_TITLE,
        SUM(E.ORIG_OPENS + E.TRANSFER_INS - E.TRANSFER_OUTS) AS NET_OPENS_EVENT_MTD
    FROM EXPOSURE_EVENTS E
    INNER JOIN WORKER_ROLE W
        ON E.WORKER_PARTY_ID = W.WORKER_PARTY_ID
    INNER JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS L
        ON E.PNC_LOSS_SK = L.PNC_LOSS_SK
       AND L.CUR_VER_IND = 'Y'
    WHERE
        (
            (W.SEGMENT = 'Non-Injury'
             AND E.CLM_GRP_LEV_5_DC IN ('COLL', 'COMP X GLASS', 'PD', 'UMPD', 'RR'))
            OR
            (W.SEGMENT = 'Injury'
             AND E.CLM_GRP_LEV_5_DC IN ('BI', 'UMBI'))
            OR
            (W.SEGMENT = 'Property'
             AND L.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO'))
        )
    GROUP BY 1, 2, 3
),

/* Slide forecast values, transcribed row-by-row from the supplied screenshots. */
FORECAST_MAP AS (
    SELECT
        COLUMN1::VARCHAR AS SEGMENT,
        COLUMN2::VARCHAR AS SUB_SEGMENT,
        COLUMN3::VARCHAR AS JOB_TITLE,
        COLUMN4::NUMBER  AS FORECASTED_NET_OPENS_MTD
    FROM VALUES
        ('Non-Injury', 'Express',         'Assoc. Auto Adjuster', 12022),
        ('Non-Injury', 'Core',            'Auto Adjuster',        14706),
        ('Non-Injury', 'Complex',         'Sr. Auto Adjuster',    15364),
        ('Non-Injury', 'ATF',             'Sr. Auto Adjuster',     1443),
        ('Non-Injury', 'Glass & Roadside','Assoc. Auto Adjuster',  1528),

        ('Injury', 'Early Settle',       'Injury Adjuster',        1785),
        ('Injury', 'Attorney Rep',       'Sr. Injury Adjuster',     903),
        ('Injury', 'UMBI',               'Sr. Injury Adjuster',     312),
        ('Injury', 'Examiner',           'Injury Examiner',          787),
        ('Injury', 'First Party Injury', 'Injury Adjuster',         2676),
        ('Injury', 'First Party Injury', 'Sr. Injury Adjuster',     NULL),

        ('Property', 'Express', 'APA',      2723),
        ('Property', 'Express', 'PA',       2320),
        ('Property', 'Express', 'PTT',        91),
        ('Property', 'Core',    'SPA',      2209),
        ('Property', 'Core',    'PAS-NII',   469),
        ('Property', 'Complex', 'PAS',      1829),
        ('Property', 'Complex', 'LL',         58),
        ('Property', 'Complex', 'GA',        212),
        ('Property', 'DCT',     'DCT PA',   2746),
        ('Property', 'DCT',     'DCT PAS',  1211)
),

ALL_KEYS AS (
    SELECT SEGMENT, SUB_SEGMENT, JOB_TITLE FROM OPEN_ROLE
    UNION
    SELECT SEGMENT, SUB_SEGMENT, JOB_TITLE FROM PENDING_ROLE
    UNION
    SELECT SEGMENT, SUB_SEGMENT, JOB_TITLE FROM EVENT_OPEN_ROLE
    UNION
    SELECT SEGMENT, SUB_SEGMENT, JOB_TITLE FROM FORECAST_MAP
)

SELECT
    K.SEGMENT,
    K.SUB_SEGMENT,
    K.JOB_TITLE,
    P.ASOFDATE,
    COALESCE(O.NET_OPENS_MTD, 0) AS NET_OPENS_MTD,
    COALESCE(PD.PENDING, 0) AS PENDING,
    FM.FORECASTED_NET_OPENS_MTD,
    CASE
        WHEN FM.FORECASTED_NET_OPENS_MTD IS NOT NULL
        THEN COALESCE(O.NET_OPENS_MTD, 0) - FM.FORECASTED_NET_OPENS_MTD
    END AS VARIANCE_TO_FORECAST,
    CASE
        WHEN FM.FORECASTED_NET_OPENS_MTD > 0
        THEN ROUND(
            (COALESCE(O.NET_OPENS_MTD, 0) - FM.FORECASTED_NET_OPENS_MTD)
            / FM.FORECASTED_NET_OPENS_MTD * 100,
            1
        )
    END AS VARIANCE_PCT,
    COALESCE(ER.NET_OPENS_EVENT_MTD, 0) AS NET_OPENS_EVENT_MTD,
    PD.PENDING_DAY_QTY_ALT,
    PD.PENDING_DISTINCT_ALT,
    PD.PENDING_INJURY_PIT_ALT
FROM ALL_KEYS K
CROSS JOIN PARAMS P
LEFT JOIN OPEN_ROLE O
    ON K.SEGMENT = O.SEGMENT
   AND K.SUB_SEGMENT = O.SUB_SEGMENT
   AND K.JOB_TITLE = O.JOB_TITLE
LEFT JOIN PENDING_ROLE PD
    ON K.SEGMENT = PD.SEGMENT
   AND K.SUB_SEGMENT = PD.SUB_SEGMENT
   AND K.JOB_TITLE = PD.JOB_TITLE
LEFT JOIN EVENT_OPEN_ROLE ER
    ON K.SEGMENT = ER.SEGMENT
   AND K.SUB_SEGMENT = ER.SUB_SEGMENT
   AND K.JOB_TITLE = ER.JOB_TITLE
LEFT JOIN FORECAST_MAP FM
    ON K.SEGMENT = FM.SEGMENT
   AND K.SUB_SEGMENT = FM.SUB_SEGMENT
   AND K.JOB_TITLE = FM.JOB_TITLE
ORDER BY
    CASE K.SEGMENT
        WHEN 'Non-Injury' THEN 1
        WHEN 'Injury' THEN 2
        WHEN 'Property' THEN 3
        ELSE 9
    END,
    CASE K.SUB_SEGMENT
        WHEN 'Express' THEN 1
        WHEN 'Core' THEN 2
        WHEN 'Complex' THEN 3
        WHEN 'ATF' THEN 4
        WHEN 'Glass & Roadside' THEN 5
        WHEN 'Early Settle' THEN 1
        WHEN 'Attorney Rep' THEN 2
        WHEN 'UMBI' THEN 3
        WHEN 'Examiner' THEN 4
        WHEN 'First Party Injury' THEN 5
        WHEN 'DCT' THEN 4
        ELSE 9
    END,
    K.JOB_TITLE;
