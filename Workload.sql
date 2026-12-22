--USE SECONDARY ROLES ALL;
/*ALTER SESSION SET ROWS_PER_RESULTSET = 0;
ALTER SESSION SET STATEMENT_TIMEOUT_IN_SECONDS = 10800;

SET CUR_MONTH_START        = (SELECT DATE_TRUNC('MONTH', CURRENT_DATE()));
SET PRIOR_MONTH_START       = (SELECT DATEADD('MONTH', -1, $CUR_MONTH_START));
SET PRIOR_YEAR_MONTH_START  = (SELECT DATEADD('YEAR', -1, $CUR_MONTH_START));
SET YTD_START               = (SELECT DATE_TRUNC('YEAR', CURRENT_DATE()));
SET PULL_START              = (SELECT LEAST($PRIOR_YEAR_MONTH_START, $YTD_START));*/
/* =====================================================================================
   OPTIMIZED VERSION of CEO_Report_Final_V2 (9) -- designed to return identical output values.
   Changes (everything else is untouched):
   1. TCOR: removed ~25 joins/CTEs whose columns never reach the output (PSP vendor tables,
      4x worker table, rental, ACV, owner address, sched-MOI, parts/labor pivots, 2 extra scans
      of APDMR_ESTIMATE_DAMAGE_LINE_INFO). Downstream keeps one row per claim/week (RN = 1).
   2. INJURY: expo / monthpriorexpo / yearpriorexpo now come from ONE pass + one window over
      CV_LOSS_EXPOSURE history (was 3 full scans + 3 full window sorts). Same row is picked
      (latest version, same NULL ordering and tie-break as the original ROW_NUMBER).
   3. INJURY: alloc / alloc_YTD / alloc_YTD_PRIOR / alloc_MO_PRIOR / alloc_YR_PRIOR no longer
      join to the expo copies (that join only added an unused column; 1 row per exposure).
   4. QUALITY: property indemnity now sums the raw allocation rows exactly like the original
      (no pre-aggregation), so values match to the last decimal even for FLOAT columns.
   5. CURRENT_EXPO_CT: identical attorney-added subquery was computed twice -> ATTY_BI_UMBI_CT.
   6. LitData: removed unused CV_LOSS join (QUALIFY already keeps 1 row per exposure).
   7. Removed CTEs never referenced by the final SELECT and ORDER BYs at the end of CTEs.
   ===================================================================================== */
-------------------------------------TCOR Metrics------------------------------
WITH  LABOR_INFO_tcor AS (
    SELECT 
        TRANSIENTKEY,
                                UPPER(TOTALTYPEDESC) AS TOT_TYPE_DC,
                                TOTALAMT,
                                TOTALHOURS
                FROM PPNCSRC.TP_CLM.APDMR_ESTIMATE_REPAIR_TOTALS_LABOR TL
    
                WHERE 1 = 1
                AND (UPPER(TL.TOTALSUBTYPE) IN ('CE', 'D2','SM') OR (UPPER(TL.TOTALTYPE) IN ('LAB', 'LAR', 'MAPA', 'PA', 'LAM', 'LAF', 'LA') AND TL.TOTALSUBTYPE IS NULL))
)

, LABOR_COST_tcor AS (
    SELECT 
        P.TRANSIENTKEY,
        IFNULL(P.TCOR_AMT_HN, 0.0) AS TCOR_AMT
                FROM (SELECT TRANSIENTKEY, TOT_TYPE_DC, TOTALAMT FROM LABOR_INFO_tcor)
                PIVOT(MAX(TOTALAMT) FOR TOT_TYPE_DC IN (
                            'TOTAL COST OF REPAIRS',
                                                                'DEDUCTIBLE',
                                                                'BODY LABOR',
                                                                'PAINT LABOR',
                                                                'PAINT SUPPLIES',
                                                                'PARTS',
                                                                'NET COST OF SUPPLEMENT',
                                                                'MECHANICAL LABOR',
                                                                'FRAME LABOR',
                'NON PAINT LABOR SUBTOTAL'
                                                                                )) AS P(TRANSIENTKEY, TCOR_AMT_HN, DDTB_AMT_HN, BDY_LAB_AMT_HN, PNT_LAB_AMT_HN, PNT_SUPPLIES_AMT_HN, PARTS_AMT_HN, SUPPLEMENT_AMT_HN, MECHANICAL_LAB_AMT_HN, FRAME_LAB_AMT_HN, TOTLABOR_AMT_HN)
)









, LASTEST_EST_VER_tcor AS (
                SELECT 
        CI.CLAIMNUM,
                                CI.TRANSIENTKEY,
                                LC.TCOR_AMT,
                                ROW_NUMBER() OVER (PARTITION BY CI.CLAIMNUM ORDER BY CI.ESTIMATECOMMITDATETIME, CI.AUDIT_INSERT_TS) AS LATEST_EST_VER,
                                CASE WHEN UPPER(DI.CURRENTESTIMATORID) LIKE '%NEED TO CHANGE%' THEN AI.PERSONIDNUM ELSE DI.CURRENTESTIMATORID END AS PSP_TXT_LATEST,
                                1 AS CLAIM_CNT
                FROM PPNCSRC.TP_CLM.APDMR_ESTIMATE_CLAIM_INFO CI
                INNER JOIN LABOR_COST_tcor LC ON CI.TRANSIENTKEY = LC.TRANSIENTKEY
                LEFT JOIN PPNCSRC.TP_CLM.APDMR_ESTIMATE_ADMIN_INFO AI ON AI.TRANSIENTKEY = CI.TRANSIENTKEY AND UPPER(AI.KEY) = 'ESTIMATOR'
                LEFT JOIN PPNCSRC.TP_CLM.APDMR_ESTIMATE_DOCUMENT_INFO DI ON CI.TRANSIENTKEY = DI.TRANSIENTKEY 
    QUALIFY ROW_NUMBER() OVER (PARTITION BY CI.CLAIMNUM ORDER BY CI.ESTIMATECOMMITDATETIME DESC,CI.AUDIT_INSERT_TS DESC) = 1
                                )
, ORGINAL_ESTIMATE_tcor AS (
    SELECT 
        CI.CLAIMNUM,
                                CI.ESTIMATECOMMITDATETIME_GMTS AS ORG_ESTIMATE_COMMIT_DATE,
                                EI.ASSIGNMENTRECEIVEDATETIME_GMTS AS ORG_ASSIGNMENT_RECEIVED_DATE,
                                CI.TRANSIENTKEY,
                                LC.TCOR_AMT AS ORG_ESTIMATE_AMT,
                                CASE WHEN UPPER(DI.CURRENTESTIMATORID) LIKE '%NEED TO CHANGE%' THEN AI.PERSONIDNUM ELSE DI.CURRENTESTIMATORID END AS ORG_PSP_TXT
    FROM PPNCSRC.TP_CLM.APDMR_ESTIMATE_CLAIM_INFO CI
                INNER JOIN LABOR_COST_tcor LC ON CI.TRANSIENTKEY = LC.TRANSIENTKEY
                INNER JOIN PPNCSRC.TP_CLM.APDMR_ESTIMATE_EVENT_INFO EI ON EI.TRANSIENTKEY = CI.TRANSIENTKEY
                LEFT JOIN PPNCSRC.TP_CLM.APDMR_ESTIMATE_ADMIN_INFO AI ON AI.TRANSIENTKEY = CI.TRANSIENTKEY AND UPPER(AI.KEY) = 'ESTIMATOR'
                LEFT JOIN PPNCSRC.TP_CLM.APDMR_ESTIMATE_DOCUMENT_INFO DI ON CI.TRANSIENTKEY = DI.TRANSIENTKEY
                QUALIFY ROW_NUMBER() OVER (PARTITION BY CI.CLAIMNUM ORDER BY CI.ESTIMATECOMMITDATETIME_GMTS ASC, CI.AUDIT_INSERT_TS ASC) = 1
)




,COMB_tcor AS (
    SELECT 
     CI.CLAIMNUM,
    SUBSTR(CI.CLAIMNUM, 0, 9) AS NI_MBR_NR_SS,
    TRY_CAST(SUBSTR(CI.CLAIMNUM, 16, 3) AS INT) AS LOSS_RPT_SEQ_NR_SS,
    TRY_CAST(SUBSTR(CI.CLAIMNUM, 19, 3) AS INT) AS LOSS_DAMAGED_SUBJECT_SEQ_NR_SS,
    LDS.LOSS_DAMAGED_SUBJECT_SK,
    LDS.PNC_LOSS_SK,
    ORGINAL_ESTIMATE.ORG_ESTIMATE_COMMIT_DATE,
    CI.ESTIMATECOMMITDATETIME_GMTS AS ESTIMATECOMMITDATETIME,
    CI.POICODE,
    ORGINAL_ESTIMATE.ORG_PSP_TXT,
    LATEST_EST.TCOR_AMT AS LATEST_TCOR,
    LATEST_EST.PSP_TXT_LATEST,
    ROW_NUMBER() OVER (PARTITION BY CI.CLAIMNUM ORDER BY CI.ESTIMATECOMMITDATETIME, CI.AUDIT_INSERT_TS) AS EST_VER
    
                FROM PPNCSRC.TP_CLM.APDMR_ESTIMATE_CLAIM_INFO CI
                LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS L ON L.NI_MBR_NR = NI_MBR_NR_SS AND L.LOSS_RPT_SEQ_NR = LOSS_RPT_SEQ_NR_SS AND L.CUR_VER_IND = 'Y'
                LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_DAMAGED_SUBJECT LDS ON LDS.PNC_LOSS_SK = L.PNC_LOSS_SK AND LDS.LOSS_DAMAGED_SUBJECT_SEQ_NR = LOSS_DAMAGED_SUBJECT_SEQ_NR_SS
                                                AND LDS.CUR_VER_IND = 'Y' 
                LEFT JOIN LASTEST_EST_VER_tcor LATEST_EST ON LATEST_EST.CLAIMNUM = CI.CLAIMNUM
                LEFT JOIN ORGINAL_ESTIMATE_tcor ORGINAL_ESTIMATE ON ORGINAL_ESTIMATE.CLAIMNUM = CI.CLAIMNUM

   
)

    









, FINAL_tcor AS (
    SELECT 
        COMB.CLAIMNUM AS CCC_CLAIM_NUMBER,
        COMB.NI_MBR_NR_SS || '-' || LOSS_RPT_SEQ_NR_SS AS USAA_CLAIM_NUMBER,
        DATE (COMB.ORG_ESTIMATE_COMMIT_DATE) AS ORGINAL_ESTIMATE_COMMIT_DT,
        COMB.ESTIMATECOMMITDATETIME AS ESTIMATE_COMMIT_TS,
        DATE (COMB.ESTIMATECOMMITDATETIME) AS ESTIMATECOMMITDATE,
        COMB.EST_VER,
        CASE WHEN COMB.POICODE = '15' THEN 'TOTAL LOSS' ELSE 'REPAIRABLE' END AS VEH_CONDITION,
                                LOSS.CAT_IND,
        COMB.LATEST_TCOR
        
                FROM COMB_tcor COMB
    
            


                 
            
                LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON LOSS.PNC_LOSS_SK = COMB.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
    
                WHERE 1 = 1
                                AND DATE (ORGINAL_ESTIMATE_COMMIT_DT) BETWEEN TO_CHAR(ADD_MONTHS(CURRENT_DATE (), - 15), 'YYYY-01-01') AND CURRENT_DATE ()
                                AND UPPER(LOSS.LOSS_DOM_FGN_LOC_DC) = 'STATE SIDE'
                                AND LOSS.LOSS_SYS_ORIG_CD = 'CLAIMS-PERS-GWCC'----keep


) 
,WE_tcor AS (
    SELECT WEEK_END FROM (
   WITH DATE_SERIES AS (
  SELECT
    DATEADD(DAY, ROW_NUMBER() OVER (ORDER BY NULL) - 1, CURRENT_DATE - 25) AS WEEK_END
  FROM
    TABLE(GENERATOR(ROWCOUNT => 42))
),
SAT_tcor AS (
  SELECT
    WEEK_END
  FROM
    DATE_SERIES
  WHERE
    EXTRACT(DAYOFWEEK FROM WEEK_END) = 6 -- 6 for Saturday
)
SELECT
  WEEK_END
FROM
  SAT_tcor
ORDER BY
  WEEK_END DESC
LIMIT 3 -- this limits the number of weeks i want to pull in 
))

,INCRE_tcor AS (
    SELECT  
        CAT_IND,
        WE.WEEK_END AS AS_OF_WEEK,
        CASE WHEN AS_OF_WEEK = MAX(AS_OF_WEEK) OVER() THEN 'Y'
        ELSE 'N' END AS Max_As_of_DATE_IND,
        USAA_CLAIM_NUMBER,
        ORGINAL_ESTIMATE_COMMIT_DT,
        --OWN_TYPE_DC,
        VEH_CONDITION,
       
        LATEST_TCOR,
        ROW_NUMBER() OVER (PARTITION BY FINAL.CCC_CLAIM_NUMBER, WE.WEEK_END ORDER BY FINAL.ESTIMATE_COMMIT_TS DESC, FINAL.EST_VER DESC ) AS RN---Keep

    FROM FINAL_tcor AS FINAL
    INNER JOIN WE_tcor as WE ON  FINAL.ESTIMATECOMMITDATE <= WE.WEEK_END 
)
--SELECT * FROM INCRE WHERE RN = 1

------------------------------------------------------------------------------------------
------------------------------------------------------------------------------------------
,monthly_aggregates_tcor AS (
    -- Step 1: Standard monthly aggregates
    SELECT
        DATE_TRUNC('month', ORGINAL_ESTIMATE_COMMIT_DT) AS Report_Month,
        SUM(LATEST_TCOR) AS monthly_tcor_sum,
        COUNT(LATEST_TCOR) AS monthly_record_count
    FROM Incre_tcor
    WHERE RN = 1 AND
       CAT_IND = 'N'
      AND VEH_CONDITION = 'REPAIRABLE'
     -- AND OWN_TYPE_DC = 'INSURED'
     AND Max_As_of_DATE_IND = 'Y'
    GROUP BY 1
),
ytd_calc_tcor as (
SELECT 
Report_Month,
monthly_tcor_sum,
monthly_record_count,
SUM(monthly_tcor_sum) OVER (PARTITION BY YEAR(Report_Month) ORDER BY Report_Month) as calendar_ytd_sum,
SUM(monthly_record_count) OVER (PARTITION BY YEAR(Report_Month) ORDER BY Report_Month) as calendar_ytd_count
from monthly_aggregates_tcor

)
,metrics_calculation_tcor1 as (
        select
        Report_Month,
        -- --- 1. MTD (90-Day Lagged) ---
        -- Fetches June 2026 values on the September 2026 row
        LAG(monthly_tcor_sum, 3) OVER (ORDER BY Report_Month) AS mtd_lag_sum,
        LAG(monthly_record_count, 3) OVER (ORDER BY Report_Month) AS mtd_lag_count
        from ytd_calc_tcor

)
,metrics_calculation_tcor AS (
    -- Step 2: Shift and pull the components for YTD, MoM, YoY, and MTD
    SELECT
        Report_Month,
        mtd_lag_sum,
        mtd_lag_count,
        -- --- 2. Previous Month (1-Month prior to Lagged MTD, i.e., 4 Months Lagged total) ---
        -- Fetches May 2026 values on the September 2026 row
        LAG(mtd_lag_sum, 1) OVER (ORDER BY Report_Month) AS prev_month_lag_sum,
        LAG(mtd_lag_count, 1) OVER (ORDER BY Report_Month) AS prev_month_lag_count,

        -- --- 3. Previous Year (12-Months prior to Lagged MTD, i.e., 15 Months Lagged total) ---
        -- Fetches June 2025 values on the September 2026 row
        LAG(mtd_lag_sum, 12) OVER (ORDER BY Report_Month) AS prev_year_lag_sum,
        LAG(mtd_lag_count, 12) OVER (ORDER BY Report_Month) AS prev_year_lag_count,

       ----4. YTD Calc ----------------
       Sum(mtd_lag_sum) OVER (PARTITION BY DATE_TRUNC('YEAR', Report_Month) ORDER BY Report_Month
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS ytd_lag_sum,
       Sum(mtd_lag_count) OVER (PARTITION BY DATE_TRUNC('YEAR', Report_Month) ORDER BY Report_Month
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS ytd_lag_count,
            
        --LAG(monthly_tcor_sum, 6, 0) OVER (  ORDER BY Report_Month) AS ytd_lag_sum,
        --LAG(monthly_record_count, 6, 0) OVER ( ORDER BY Report_Month) AS ytd_lag_count,
        

    FROM metrics_calculation_tcor1

)
-- Step 3: Perform the final calculations
,final_tcor_Calc AS (
SELECT
    Report_Month,
    -- 1. OVERWRITTEN "CurrentMonth_TCOR" (Shows the 90-Day Lagged June Value instead of September)
    ROUND(mtd_lag_sum / NULLIF(mtd_lag_count, 0), 0) AS CurrentMonth_TCOR,
    -- 2. MoM Change of the Lagged Month (June 2026 vs May 2026)
    ROUND( ( (mtd_lag_sum / NULLIF(mtd_lag_count, 0)) - (prev_month_lag_sum / NULLIF(prev_month_lag_count, 0)) )/
        NULLIF(prev_month_lag_sum / NULLIF(prev_month_lag_count, 0), 0) * 100,1) AS MoM_Change_Pct,

    -- 3. YoY Change of the Lagged Month (June 2026 vs June 2025)
    ROUND( ( (mtd_lag_sum / NULLIF(mtd_lag_count, 0)) - (prev_year_lag_sum / NULLIF(prev_year_lag_count, 0)) ) /
        NULLIF(prev_year_lag_sum / NULLIF(prev_year_lag_count, 0), 0) * 100, 1 ) AS YoY_Change_Pct,
    ---4. YTD Calc lagged YTD JAN to 90 day lag i.e. Oct last year
      --(ytd_lag_sum/NULLIF(ytd_lag_count,0)) AS YTD_TCOR,
      AVG(CurrentMonth_TCOR) OVER ( PARTITION BY DATE_TRUNC('YEAR', Report_Month)
            ORDER BY Report_Month
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS YTD_TCOR
    
FROM
    metrics_calculation_tcor
--ORDER BY Report_Month DESC)
    QUALIFY ROW_NUMBER() OVER (ORDER BY Report_Month DESC) =1
    --select * from final_tcor_Calc
    )

-------------------------------------STARS Metric -------------------------------
 

-- FINAL OUTPUT



----*/-----------------Subro Metric -------------------
,GW AS
    (select
    subrogationsummaryid
    ,min(apdtimestamp_ext) as SNDEMDMG_CPL_TS
        from PPNCSRC.CLM_CC.CC_SUBROADVERSEPARTY 
            where apdtimestamp_ext is not null 
    group by 1
)

--grab associated claims IDs
,A AS 
(select 
    gw.subrogationsummaryid
    ,gw.sndemdmg_cpl_ts
    ,ss.claimid
from gw left join PPNCSRC.CLM_CC.CC_SUBROGATIONSUMMARY ss on gw.subrogationsummaryid = ss.id
qualify row_number() over (partition by ss.id order by ss.beanversion desc) = 1) --most recent version of the subro summary

--grab claim publicids
,B as 
(select 
    C.publicid
    ,A.sndemdmg_cpl_ts
from A left join PPNCSRC.CLM_CC.CC_CLAIM C on A.claimid = C.id
qualify row_number() over (partition by c.id order by c.beanversion desc) = 1)--most recent version of the claim

--grab PNC_LOSS_SK to bring back to CWH
,key as (
select 
    key.PNC_LOSS_SK
    ,B.sndemdmg_cpl_ts
from B left join PPNCCWH.CWH_KEYS.SK_PNC_LOSS key on B.publicid = key.cc_claim_publicid
--where pnc_loss_sk in ('11414407','71962753')
)


--Latest HSD Completed 

,cc_subro_agg as (
select distinct act.CLAIMID
        ,last_day(max(act.updatetime_cst_ts)) as mo_end_dt
        ,max(act.updatetime_cst_ts) as HSD_Compl_ts
from ppncsrc.clm_cc.cc_activity act
    inner join ppncsrc.clm_cc.cc_activitypattern pat on (act.activitypatternid = pat.id)
	inner join ppncsrc.clm_cc.cctl_activitystatus status on (act.status = status.id)
where pat.code in ('handle_subrogationfordamage_Ext') and status.typecode ='complete' 
group by 1
having LAST_DAY(DATE_TRUNC('month',mo_end_dt)) < LAST_DAY(DATE_TRUNC('month',current_date())) --- this will always show previous complete full month back date as subro would not show current date values
--having year(mo_end_dt) = year(current_date) and month(mo_end_dt) < month(current_date)
--having mo_end_dt BETWEEN '2023-01-01' AND '2024-04-30'
)

,cc_sub0 as (
	select
		clkey.pnc_loss_sk
        ,cc_subro_agg.mo_end_dt
        ,cc_subro_agg.HSD_Compl_ts
    from 
    PPNCSRC.CLM_CC.CC_CLAIM cc_c
	inner join cc_subro_agg on cc_subro_agg.claimid = cc_c.id
	inner join PPNCCWH.CWH_KEYS.SK_PNC_LOSS clkey on cc_c.publicid = clkey.cc_claim_publicid 
 -- where pnc_loss_sk in ('11414407','71962753');
            qualify row_number() over (partition by cc_c.id order by cc_c.beanversion desc) = 1
	)

--;select * from PPNCCWH.CWH_KEYS.SK_PNC_LOSS  where pnc_loss_sk = '16023';
    

-- added the latest unit to own in a completed status

,GW_CPL_HSD_UNIT as (
    
SELECT S.PNC_LOSS_SK
FROM 

    (
    Select 
    A.PNC_LOSS_SK
    ,A.LOSS_ACTY_OWN_EMPL_ID
    ,A.REC_EFF_TS
    --,* 
    from PPNCCWH.CWH_CLAIMS.CV_LOSS_ACTY A
    where A.LOSS_ACTY_CD = 'handle_subrogationfordamage_Ext' AND A.LOSS_ACTY_STAT_NM IN ('COMPLETE', 'CANCELED') AND A.REC_SYS_ORIG_CD = 'CLAIMS-PERS-GWCC'
    QUALIFY ROW_NUMBER() OVER (PARTITION BY A.PNC_LOSS_SK ORDER BY A.REC_EFF_TS DESC) = 1
    ) S
LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR ON S.LOSS_ACTY_OWN_EMPL_ID = WR.WORKER_PARTY_ID AND S.REC_EFF_TS >= WR.VALID_FROM_TS AND S.REC_EFF_TS < WR.VALID_TO_TS

)

,cc_sub as (
select 
      cc_sub0.pnc_loss_sk
    ,sndemdmg_cpl_ts
    --,cc_sub0.cpl_ts
    ,cc_sub0.HSD_Compl_ts
    ,cc_sub0.*
from cc_sub0 inner join key using (pnc_loss_sk) 
LEFT JOIN GW_CPL_HSD_UNIT cc_hsd ON cc_sub0.pnc_loss_sk = cc_hsd.pnc_loss_sk
where sndemdmg_cpl_ts < cc_sub0.HSD_Compl_ts
)

--Latest HSD Completed 

,cc_subro_agg as (
select distinct act.CLAIMID
        ,last_day(max(act.updatetime_cst_ts)) as mo_end_dt
        --,status.typecode
        --,pat.code
from ppncsrc.clm_cc.cc_activity act
    inner join ppncsrc.clm_cc.cc_activitypattern pat on (act.activitypatternid = pat.id)
	inner join ppncsrc.clm_cc.cctl_activitystatus status on (act.status = status.id)
where pat.code in ('handle_subrogationfordamage_Ext') and status.typecode ='complete' 
group by 1
)

,cc_sub0 as (
	select
		clkey.pnc_loss_sk
        ,cc_subro_agg.mo_end_dt
    from 
    PPNCSRC.CLM_CC.CC_CLAIM cc_c
	inner join cc_subro_agg on cc_subro_agg.claimid = cc_c.id
	inner join PPNCCWH.CWH_KEYS.SK_PNC_LOSS clkey on cc_c.publicid = clkey.cc_claim_publicid 
 -- where pnc_loss_sk in ('11414407','71962753');
            qualify row_number() over (partition by cc_c.id order by cc_c.beanversion desc) = 1
	)

,cc_sub as (
select 
    
    cc_sub0.pnc_loss_sk
    ,sndemdmg_cpl_ts
    ,cc_sub0.*
from cc_sub0 inner join key using (pnc_loss_sk) 
)

,gwcc_subro_agg as (
select distinct
 cl.pnc_loss_sk
 ,cle.loss_exposure_sk
 ,cc_sub.mo_end_dt
 ,case when cl.loss_loc_cd IN ('AL','DC','MD','NC','VA') AND cl.loss_lev_aflt_pct = 0 THEN 100
        when cl.loss_loc_cd IN ('AK','AZ','CA','KY','LA','MO','MS','NM','RI','SD','WA','NY') THEN 100-cl.loss_lev_aflt_pct --PURE COMPARATIVE LIKE INTERNATIONAL
        when cl.loss_loc_cd IN ('AR','CO','GA','ID','KS','ME','ND','NE','SC','TN','UT','WV') AND cl.loss_lev_aflt_pct<50 THEN 100-cl.loss_lev_aflt_pct
        when cl.loss_loc_cd IN ('CT','DE','FL','HI','IA','IL','IN','MA','MI','MN','MT','NH','NJ','NV','OH','OK','OR','PA','TX','VT','WI','WY') AND cl.loss_lev_aflt_pct<51 THEN 100-cl.loss_lev_aflt_pct -- FL changed to modified comparate negligence on 3/24/23
        else 0 end as RECOVERY_PERCENT
from cc_sub 
inner join PPNCCWH.cwh_claims.cv_loss cl using (pnc_loss_sk)
inner join PPNCCWH.cwh_claims.cv_loss_exposure cle using (pnc_loss_sk)
where cl.cur_ver_ind = 'Y' 
    and cl.loss_dom_fgn_loc_dc = 'STATE SIDE'
    and cl.liab_asmt_stat_dc = 'COMPLETE'
    and cle.cur_ver_ind = 'Y'
    --HSD coverages
    AND cle.clm_grp_lev_5_dc IN ('COLL','RR','UMPD','TL','COMP X GLASS')
)
,gwcc_clms as(
select 
    gsa.pnc_loss_sk
    ,gsa.mo_end_dt
    ,-1*sum(alloc_net_sbro_rcvry_amt) as Net_Subro
    ,sum((alloc_gross_indm_amt+alloc_net_salv_rcvry_amt)*recovery_percent/100) as Expected_Recovery  
    from gwcc_subro_agg gsa 
    inner join PPNCCWH.cwh_claims.cv_loss_allocation cla on gsa.loss_exposure_sk = cla.loss_exposure_sk
where cla.cur_ver_ind = 'Y' 
    AND ACCT_ENTRY_ACTN_DC  in ('POST','ADJUSTMENT','SUBMITTED','RECODED')     -- in ('SUBMITTED')   Replaced this filter with the ALR filter
    and cla.alloc_bnft_dc in ('VEHICLE','LOSS OF USE','ROADSIDE ASSISTANCE')
    and ACC_ENY_SEQ_NR = 1
    and cost_ctgy_dc <> 'CAR REPLACEMENT ASSISTANCE'
group by all
--having net_subro <> 0
)

,gwcc_agg as (
select
    pnc_loss_sk
    ,mo_end_dt
    ,sum(Net_Subro) as Net_Subro
    ,sum(Expected_Recovery) as Expected_Recovery
from gwcc_clms
group by all
),

ALR_SND AS
(
select
    los_id
    ,MIN(WI.DT_REC_CHG_TS) AS SNDEMDMG_CPL_TS
from PPNCSRC.CLM_CLR.WR_WKITM_LS_AUDIT_HIS WI
WHERE WI.WRK_ITM_TYP_CD ='SNDEMDMG' AND WI.STA_CD in ('CPL','TCP') and WI.DT_REC_CHG_TS is not null
group by 1
)

--Find the latest HSD close date for each claim in the window 
,alr_subro as(
select 
  los_id
  ,max(dt_rec_chg_ts) as rec_eff_ts
from (
		select 
            case when sta_cd in ('NEW','PND','STR') then 'OPEN' when sta_cd in ('CPL','TCP') then 'CLOSE' else 'OTH' end as status_cd
            ,los_id
			,dt_rec_chg_ts
		from ppncsrc.clm_clr.wr_wkitm_ls_audit_his
		where wrk_itm_typ_cd in ('HNDSBRDM','HNDSUBIN')  
            and year(dt_rec_chg_ts) = year(current_date) and month(dt_rec_chg_ts) < month(current_date)
		)
 where status_cd = 'CLOSE'
 group by all 
 )
 ,alr_subro_grp_id as(
 select
     alr_subro.*
     ,wlah.grp_id
from alr_subro inner join ppncsrc.clm_clr.wr_wkitm_ls_audit_his wlah on alr_subro.los_id=wlah.los_id and alr_subro.rec_eff_ts=wlah.dt_rec_chg_ts
)
 ,alr_join as (
 select
     alr_subro_grp_id.*
from alr_subro_grp_id inner join alr_snd using(los_id)
where rec_eff_ts >= SNDEMDMG_CPL_TS
 )

,alr_subro_agg as (
	select distinct
        cle.loss_exposure_sk
        ,cle.pnc_loss_sk
        ,last_day(rec_eff_ts) as mo_end_dt
        ,alr_join.grp_id
        ,case when cl.loss_loc_cd IN ('AL','DC','MD','NC','VA') AND cl.loss_lev_aflt_pct = 0 THEN 100
        when cl.loss_loc_cd IN ('AK','AZ','CA','KY','LA','MO','MS','NM','RI','SD','WA','NY') THEN 100-cl.loss_lev_aflt_pct
        when cl.loss_loc_cd IN ('AR','CO','GA','ID','KS','ME','ND','NE','SC','TN','UT','WV') AND cl.loss_lev_aflt_pct<50 THEN 100-cl.loss_lev_aflt_pct
        when cl.loss_loc_cd IN ('CT','DE','FL','HI','IA','IL','IN','MA','MI','MN','MT','NH','NJ','NV','OH','OK','OR','PA','TX','VT','WI','WY') AND cl.loss_lev_aflt_pct<51 THEN 100-cl.loss_lev_aflt_pct -- FL changed to modified comparate negligence on 3/24/23
        else 0 end as RECOVERY_PERCENT
  	from alr_join
        inner join PPNCCWH.cwh_keys.sk_pnc_loss spl on alr_join.los_id = spl.clr_los_id 
        inner join PPNCCWH.cwh_claims.cv_loss cl on cl.pnc_loss_sk = spl.pnc_loss_sk
        inner join PPNCCWH.cwh_keys.sk_loss_exposure sle on alr_join.los_id = sle.clr_los_id 
        inner join PPNCCWH.cwh_claims.cv_loss_exposure cle on cle.loss_exposure_sk = sle.loss_exposure_sk
    where cl.cur_ver_ind = 'Y' 
    and cle.cur_ver_ind = 'Y'
        AND cle.clm_grp_lev_5_dc IN ('COLL','RR','UMPD','UMBI','TL','COMP X GLASS')
        and loss_dom_fgn_loc_dc = 'STATE SIDE'
        and cl.liab_asmt_stat_dc = 'COMPLETE'
	)

,clms as(
    select
        asa.pnc_loss_sk
        ,asa.mo_end_dt
        ,sum(-1*alloc_net_sbro_rcvry_amt) as Net_Subro
        ,sum((alloc_GROSS_indm_amt+alloc_net_salv_rcvry_amt)*recovery_percent/100) as Expected_Recovery
from alr_subro_agg asa 
inner join PPNCCWH.cwh_claims.cv_loss_allocation cla on asa.loss_exposure_sk = cla.loss_exposure_sk
where cla.cur_ver_ind = 'Y'
AND ACCT_ENTRY_ACTN_DC in ('POST','ADJUSTMENT','SUBMITTED','RECODED')
and cla.alloc_bnft_dc in ('VEHICLE','LOSS OF USE','ROADSIDE ASSISTANCE')
and cost_ctgy_dc <> 'CAR REPLACEMENT ASSISTANCE'
group by all
)

--Getting amounts from allocation table
,ALR_agg as (
select 
    clms.pnc_loss_sk
   ,clms.mo_end_dt
    ,sum(clms.Net_Subro) as Net_Subro
    ,sum(clms.Expected_Recovery) as Expected_Recovery
from clms
group by all 
--order by 1,2
),


Combined_ALR_CC as (
(select
    pnc_loss_sk
    ,mo_end_dt
    ,Net_Subro
    ,Expected_Recovery
from gwcc_agg order by mo_end_dt)
UNION ALL
(select
    pnc_loss_sk
    ,mo_end_dt
    ,Net_Subro
    ,Expected_Recovery 
from ALR_agg order by mo_end_dt))

,Agg_cte as (
    Select 
    C.mo_end_dt
    ,L.pnc_line_of_bus_cd
    ,sum(C.Net_Subro) as Net_Subro
    ,sum(C.Expected_Recovery) as Expected_Recovery
    
From Combined_ALR_CC C
--- Join indicators here
left join PPNCCWH.CWH_CLAIMS.CV_LOSS L on L.PNC_LOSS_SK = C.pnc_loss_sk AND L.CUR_VER_IND = 'Y'
GROUP BY ALL
--ORDER BY 1,3,2

)

,MONTHLY_AGG AS (
    SELECT 
        mo_end_dt,
        sum(Net_Subro) AS monthly_net_subro,
        sum(Expected_Recovery) AS monthly_expected_recovery
       --sum(Net_Subro)/sum(NULLIF(Expected_Recovery, 0)) *100 as Subro_Metric,
       --SUM(Net_Subro) OVER (PARTITION BY YEAR(mo_end_dt) ORDER BY mo_end_dt) AS YTD_Net_Subro,
       --SUM(Expected_Recovery) OVER (PARTITION BY YEAR(mo_end_dt) ORDER BY mo_end_dt) AS YTD_Expected_Recovery
    FROM Agg_cte 
    GROUP BY
        mo_end_dt
)
--select * from MONTHLY_AGG

,CALCULATED_METRICS AS (
    SELECT
        mo_end_dt,
        (monthly_net_subro/NULLIF(monthly_expected_recovery,0)) *100 as Subro_Metric,
        -- Calculate running YTD totals for Net Subro and Expected Recovery
        SUM(monthly_net_subro) OVER (PARTITION BY YEAR(mo_end_dt) ORDER BY mo_end_dt) AS YTD_Net_Subro,
        SUM(monthly_expected_recovery) OVER (PARTITION BY YEAR(mo_end_dt) ORDER BY mo_end_dt) AS YTD_Expected_Recovery,
        
          -- Calculate MoM prev value
        LAG(Subro_Metric, 1) OVER (ORDER BY mo_end_dt) AS MoM_Prev_NetSubro,
        -- Calculate YoY prev value
        LAG(Subro_Metric , 12) OVER ( ORDER BY mo_end_dt) AS YoY_Prev_NetSubro,
        monthly_net_subro
       
    FROM MONTHLY_AGG
)
--select * from CALCULATED_METRICS

,FINAL_METRICS_subro AS (
    SELECT
        mo_end_dt,
        Subro_Metric,
        YTD_Net_Subro,
        YTD_Expected_Recovery,
        -- Calculate MoM Change
        (Subro_Metric - MoM_Prev_NetSubro) AS MoM_NetSubro_Change,
        -- Calculate YoY Change
        (Subro_Metric - YoY_Prev_NetSubro) AS YoY_NetSubro_Change,
        -- Calculate the final YTD percentage
        (YTD_Net_Subro / NULLIF(YTD_Expected_Recovery, 0)) * 100 AS YTD_NetSubro_pct
    FROM CALCULATED_METRICS
)
-- Final Step: Select the results for the latest month only
 ,Subro_final_Metric AS (
        SELECT
            mo_end_dt,
            Subro_Metric,
            ROUND(MoM_NetSubro_Change, 1) AS MoMChange,
            ROUND(YoY_NetSubro_Change, 1) AS YoYChange,
            ROUND(YTD_NetSubro_pct, 1) AS YTDNetSubro_pct
            FROM FINAL_METRICS_subro
            -- Use QUALIFY to get the latest month's data for each group
            QUALIFY ROW_NUMBER() OVER ( ORDER BY mo_end_dt DESC) =1
            --ORDER BY CC_L11_GRP;
)

--SELECT * FROM Subro_final_Metric

------------------------Manager Intervention and Service/Comms Metric --------------------------------
--------------set statements are at the begining of this sql query before WITH clause
, AUDIT AS (
    SELECT * FROM PPNCSRC.CLM_DGTL.CARS_AUDIT
    QUALIFY ROW_NUMBER() OVER (PARTITION BY ID ORDER BY LASTMODIFIEDDATE_TS DESC) = 1
),
AUDIT_DATASET AS (
    SELECT * FROM PPNCSRC.CLM_DGTL.CARS_AUDIT_DATASET
    QUALIFY ROW_NUMBER() OVER (PARTITION BY ID ORDER BY LASTMODIFIEDDATE_TS DESC) = 1
),
AUDIT_FILE AS (
    SELECT * FROM PPNCSRC.CLM_DGTL.CARS_AUDIT_FILE
    QUALIFY ROW_NUMBER() OVER (PARTITION BY ID ORDER BY LASTMODIFIEDDATE_TS DESC) = 1
),
AUDIT_FILE_ANSWER AS (
    SELECT * FROM PPNCSRC.CLM_DGTL.CARS_AUDIT_FILE_ANSWER
    QUALIFY ROW_NUMBER() OVER (PARTITION BY ID ORDER BY LASTMODIFIEDDATE_TS DESC) = 1
),
BASE AS (
    SELECT
          AUDIT_FILE_ANSWER.PROCESS_INVENTORY__C              AS QUESTION
        , CASE
            WHEN AUDIT.NAME ILIKE ANY ('QIQA - auto early settle%', 'QIQA - auto first party%') THEN 'Auto Injury'
            WHEN AUDIT.NAME ILIKE ANY ('QIQA - auto express%', 'QIQA - auto complex%', 'QIQA - auto core%') THEN 'Auto Non-Injury'
            WHEN AUDIT.NAME ILIKE ANY ('QIQA - property complex%', 'QIQA - property dct%', 'QIQA - auto cat%'
                                     , 'QIQA - property express%', 'QIQA - property core%') THEN 'Property'
          END                                                  AS LOB
        , DATE_TRUNC('MONTH', AUDIT_DATASET.DATA_DATE__C)     AS AUDIT_MONTH
        , AUDIT_FILE_ANSWER.WTD_ACCURATE__C                   AS WTD_ACCURATE
        , AUDIT_FILE_ANSWER.WTD_ERROR__C                      AS WTD_ERROR
    FROM AUDIT
    INNER JOIN AUDIT_DATASET     ON AUDIT_DATASET.AUDIT__C          = AUDIT.ID
    INNER JOIN AUDIT_FILE        ON AUDIT_FILE.AUDIT_DATASET__C     = AUDIT_DATASET.ID
    INNER JOIN AUDIT_FILE_ANSWER ON AUDIT_FILE_ANSWER.AUDIT_FILE__C = AUDIT_FILE.ID
    WHERE 1 = 1
        -- pull window: covers YTD start, prior-year comparison month, and current month
        AND AUDIT_DATASET.DATA_DATE__C >= $PULL_START
        AND AUDIT_DATASET.DATA_DATE__C <  DATEADD('MONTH', 1, $CUR_MONTH_START)
        -- standard file-quality filters
        AND AUDIT_FILE.FILE_DISQUALIFIED__C = FALSE
        AND AUDIT_FILE.SHADOW_FLAG__C       = FALSE
        AND AUDIT_FILE.FOLLOWUP_FLAG__C     = FALSE
        AND AUDIT_FILE.FILE_COMPLETE__C     = TRUE
        AND AUDIT.IS3RDPARTYVENDORAUDIT__C  = FALSE
        -- the two questions in scope
        AND AUDIT_FILE_ANSWER.PROCESS_INVENTORY__C IN ('Communication (Service)', 'Manager Intervention')
        -- QIQA population: Auto Non-Injury (full) + Property (full) + Injury (FPI & Early
        -- Settlement only -- Attorney Rep / Examiner / UM-UIM deliberately omitted here)
        AND AUDIT.NAME ILIKE ANY (
              'QIQA - auto early settle%'   -- Injury: Early Settlement
            , 'QIQA - auto first party%'    -- Injury: First Party Injury
            , 'QIQA - auto express%'        -- Auto Non-Injury
            , 'QIQA - auto complex%'        -- Auto Non-Injury
            , 'QIQA - auto core%'           -- Auto Non-Injury
            , 'QIQA - property complex%'    -- Property
            , 'QIQA - property dct%'        -- Property DCT/CAT
            , 'QIQA - auto cat%'            -- Property DCT/CAT companion (Property, despite "auto" in the name)
            , 'QIQA - property express%'    -- Property
            , 'QIQA - property core%'       -- Property
        )
),
AGG AS (
    SELECT
          QUESTION
        , LOB
        , SUM(IFF(AUDIT_MONTH = $CUR_MONTH_START,       WTD_ACCURATE, 0)) AS CUR_MO_ACCURATE
        , SUM(IFF(AUDIT_MONTH = $CUR_MONTH_START,       WTD_ERROR,    0)) AS CUR_MO_ERROR
        , SUM(IFF(AUDIT_MONTH = $PRIOR_MONTH_START,      WTD_ACCURATE, 0)) AS PRIOR_MO_ACCURATE
        , SUM(IFF(AUDIT_MONTH = $PRIOR_MONTH_START,      WTD_ERROR,    0)) AS PRIOR_MO_ERROR
        , SUM(IFF(AUDIT_MONTH = $PRIOR_YEAR_MONTH_START,  WTD_ACCURATE, 0)) AS PRIOR_YR_MO_ACCURATE
        , SUM(IFF(AUDIT_MONTH = $PRIOR_YEAR_MONTH_START,  WTD_ERROR,    0)) AS PRIOR_YR_MO_ERROR
        , SUM(IFF(AUDIT_MONTH BETWEEN $YTD_START AND $CUR_MONTH_START, WTD_ACCURATE, 0)) AS YTD_ACCURATE
        , SUM(IFF(AUDIT_MONTH BETWEEN $YTD_START AND $CUR_MONTH_START, WTD_ERROR,    0)) AS YTD_ERROR
    FROM BASE
    GROUP BY ALL
)
, Service_Comms_Final as (
SELECT
      QUESTION
    , LOB
    , $CUR_MONTH_START as AS_OF_DT
    -- ---------- current month ----------
    , ROUND(DIV0(CUR_MO_ACCURATE, CUR_MO_ACCURATE + CUR_MO_ERROR) * 100, 1)          AS CURRENT_MONTH_MEETS_RATE_PCT
    -- ---------- MoM ----------
    , ROUND(DIV0(PRIOR_MO_ACCURATE, PRIOR_MO_ACCURATE + PRIOR_MO_ERROR) * 100, 1)     AS PRIOR_MONTH_MEETS_RATE_PCT
    , ROUND(
          DIV0(CUR_MO_ACCURATE, CUR_MO_ACCURATE + CUR_MO_ERROR) * 100
        - DIV0(PRIOR_MO_ACCURATE, PRIOR_MO_ACCURATE + PRIOR_MO_ERROR) * 100
      , 1)                                                                            AS MOM_CHANGE_PTS
    -- ---------- YoY (vs same month last year) ----------
    , ROUND(DIV0(PRIOR_YR_MO_ACCURATE, PRIOR_YR_MO_ACCURATE + PRIOR_YR_MO_ERROR) * 100, 1) AS PRIOR_YEAR_MONTH_MEETS_RATE_PCT
    , ROUND(
          DIV0(CUR_MO_ACCURATE, CUR_MO_ACCURATE + CUR_MO_ERROR) * 100
        - DIV0(PRIOR_YR_MO_ACCURATE, PRIOR_YR_MO_ACCURATE + PRIOR_YR_MO_ERROR) * 100
      , 1)                                                                            AS YOY_CHANGE_PTS
    -- ---------- YTD (current year) ----------
    , ROUND(DIV0(YTD_ACCURATE, YTD_ACCURATE + YTD_ERROR) * 100, 1)                    AS YTD_MEETS_RATE_PCT
    -- ---------- volumes, for sanity-checking / footnotes ----------
    /*, (CUR_MO_ACCURATE + CUR_MO_ERROR)        AS CUR_MO_SCORABLE_ANSWERS
    , (PRIOR_MO_ACCURATE + PRIOR_MO_ERROR)    AS PRIOR_MO_SCORABLE_ANSWERS
    , (PRIOR_YR_MO_ACCURATE + PRIOR_YR_MO_ERROR) AS PRIOR_YR_MO_SCORABLE_ANSWERS
    , (YTD_ACCURATE + YTD_ERROR)              AS YTD_SCORABLE_ANSWERS */
FROM AGG
)
-------------------------Quality Metric --------------------------------
  , /*======================== SHARED BUILDING BLOCKS ========================*/

-- Loss-level indemnity sum + first allocation timestamp (used by Auto Non-Inj, Auto CAT and digital check).
-- SUM(NVL(x,0)) gives identical results to SUM(x) everywhere it is used (NVL'd afterwards / tested with > 0).
ALLOC_LOSS AS (
    SELECT PNC_LOSS_SK,
           SUM(NVL(ALLOC_STD_INDM_AMT,0)) AS NET_INDM_AMT,
           MIN(FACT_EFFECTIVE_TS)         AS PMT
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION
    GROUP BY 1
)

-- ALL_XPO_STAT = 0 -> claim has no BI/UMBI exposures (shared by NONINJ and AUTO_CAT).
, XPO_STAT AS (
    SELECT PNC_LOSS_SK,
           SUM(CASE WHEN CLM_GRP_LEV_5_DC IN ('BI','UMBI') THEN 1 ELSE 0 END) AS ALL_XPO_STAT
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE
    WHERE CUR_VER_IND = 'Y'
    GROUP BY 1
)

/*======================== AUTO FIRST PARTY INJURY ========================*/
, FPI_MAIN AS (
    SELECT
        LOSSVER.PNC_LOSS_SK,
        DATE(EXPVER.XPO_ORIGL_CLS_DT)     AS AS_OF_DT,
        LAST_DAY(EXPVER.XPO_ORIGL_CLS_DT) AS END_OF_MONTH_DT,
        'AUTO'                            AS LOB,
        'AUTO FIRST PARTY INJURY'         AS SEGMENT
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS LOSSVER
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPVER ON LOSSVER.PNC_LOSS_SK = EXPVER.PNC_LOSS_SK
        INNER JOIN (
            SELECT PNC_LOSS_SK, LOSS_EXPOSURE_SK
            FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE
            WHERE CUR_VER_IND = 'Y' AND XPO_DRVD_STAT_DC IN ('CLOSED','RECLOSED') AND CLM_GRP_LEV_5_DC IN ('PIP','MP')
            QUALIFY ROW_NUMBER() OVER (PARTITION BY PNC_LOSS_SK ORDER BY XPO_ORIGL_CLS_TS DESC) = 1
        ) EXPVER1 ON EXPVER.LOSS_EXPOSURE_SK = EXPVER1.LOSS_EXPOSURE_SK
        INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WRK
            ON RIGHT(EXPVER.XPO_OWN_EMP_NR,5) = WRK.WORKER_PARTY_ID
           AND EXPVER.XPO_ORIGL_CLS_DT >= WRK.VALID_FROM_TS AND EXPVER.XPO_ORIGL_CLS_DT < WRK.VALID_TO_TS
    WHERE LOSSVER.PNC_LINE_OF_BUS_DC IN ('AUT','PERSONAL AUTO')
        AND LOSSVER.LOSS_RPT_STAT_DC = 'LOSS'
        AND LOSSVER.LOSS_NAT_CTGY_LOC_GRP_DC = 'COUNTRYWIDE'
        AND EXPVER.CLM_GRP_LEV_5_DC IN ('PIP','MP')
        AND LOSSVER.CUR_VER_IND = 'Y'
        AND WRK.ORGANIZATION_UNIT_NM NOT LIKE '%NOBLR%'
        AND TO_DATE(EXPVER.XPO_ORIGL_CLS_DT) >= DATE(YEAR(DATE(CURRENT_DATE()))-3 || '-01-01')
        AND LOSSVER.PNC_LOSS_SK NOT IN (   -- kept as NOT IN (null-aware semantics preserved)
                SELECT PNC_LOSS_SK
                FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE
                WHERE CUR_VER_IND = 'Y'
                  AND XPO_DRVD_STAT_DC NOT IN ('CLOSED','RECLOSED','DELETE','-')
                  AND CLM_GRP_LEV_5_DC IN ('PIP','MP'))
        AND DATEDIFF(DAY, EXPVER.XPO_ORIGL_OPEN_DT, EXPVER.XPO_ORIGL_CLS_DT) <= 180
        AND WRK.JOB_TITLE_DC IN ('Sr. Injury Adjuster','Injury Adjuster')
        AND DATEDIFF(DAY, WRK.ORIGINAL_HIRE_DT, LAST_DAY(ADD_MONTHS(CURRENT_DATE,-1))) > 60
    QUALIFY ROW_NUMBER() OVER (PARTITION BY LOSSVER.PNC_LOSS_SK ORDER BY EXPVER.XPO_ORIGL_CLS_DT DESC) = 1
)
, FPI_INDEM AS (   -- Indemnity paid on PIP and MP exposures only
    SELECT A.PNC_LOSS_SK, SUM(NVL(A.ALLOC_STD_INDM_AMT,0)) AS ALL_NET_INDM_AMT
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION A
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E ON A.LOSS_EXPOSURE_SK = E.LOSS_EXPOSURE_SK AND E.CUR_VER_IND = 'Y'
    WHERE E.CLM_GRP_LEV_5_DC IN ('PIP','MP') AND A.ALLOC_BNFT_RSN_LEV_5_DC = 'STANDARD INDEMNITY'
    GROUP BY 1
)
, FPI AS (
    SELECT M.AS_OF_DT, M.END_OF_MONTH_DT, M.LOB, M.SEGMENT,
           COUNT(DISTINCT M.PNC_LOSS_SK) AS CLAIM_CNT,
           SUM(I.ALL_NET_INDM_AMT)       AS STD_IND_AMT
    FROM FPI_MAIN M
        LEFT JOIN FPI_INDEM I ON M.PNC_LOSS_SK = I.PNC_LOSS_SK
    GROUP BY 1,2,3,4
)

/*======================== AUTO 3P INJURY (Early Settlement, Atty Rep, Examiner, UM/UIM) ========================*/
, INJ_MAIN AS (
    SELECT
        LOSSVER.PNC_LOSS_SK,
        DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS)           AS AS_OF_DT,
        LAST_DAY(DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS)) AS END_OF_MONTH_DT,
        'AUTO'                                      AS LOB,
        CASE WHEN YEAR(LOSSVER.LOSS_ORIGL_CLOSE_TS) <> 1800 THEN TO_DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS) ELSE NULL END AS LOSS_ORIGINAL_CLOSE_DT,
        CASE WHEN PARTY.LOSS_PARTY_SK IS NOT NULL THEN 'Y' ELSE 'N' END AS ATTY_IND,
        CASE WHEN WRK.JOB_TITLE_DC = WRK1.JOB_TITLE_DC AND WRK1.JOB_TITLE_DC IN ('Sr. Injury Adjuster') AND EXPVER.CLM_GRP_LEV_5_DC IN ('BI') AND ATTY_IND='Y' THEN 'AUTO ATTORNEY_REPRESENTED'
             WHEN WRK.JOB_TITLE_DC = WRK1.JOB_TITLE_DC AND WRK1.JOB_TITLE_DC IN ('Injury Adjuster') AND EXPVER.CLM_GRP_LEV_5_DC IN ('BI') AND ATTY_IND='N' THEN 'AUTO EARLY SETTLEMENT'
             WHEN WRK.JOB_TITLE_DC = WRK1.JOB_TITLE_DC AND ((WRK1.JOB_TITLE_DC IN ('Injury Examiner') AND EXPVER.CLM_GRP_LEV_5_DC IN ('BI')) OR (WRK1.JOB_TITLE_DC ILIKE '%Examiner%' AND EXPVER.CLM_GRP_LEV_5_DC IN ('BODILY INJURY','MEDICAL PAYMENTS'))) THEN 'AUTO EXAMINER'
             WHEN WRK.JOB_TITLE_DC = WRK1.JOB_TITLE_DC AND WRK1.JOB_TITLE_DC IN ('Sr. Injury Adjuster','Injury Examiner') AND EXPVER.CLM_GRP_LEV_5_DC IN ('UMBI') THEN 'AUTO UM-UIM'
        END AS SEGMENT,
        DATEDIFF(DAY, LOSSVER.FNOL_DT, LOSS_ORIGINAL_CLOSE_DT) AS DAYS_FNOL_ORIG_CLOSE
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS LOSSVER
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPVER ON LOSSVER.PNC_LOSS_SK = EXPVER.PNC_LOSS_SK AND EXPVER.CUR_VER_IND = 'Y'
        LEFT JOIN (
            SELECT LOSS_PARTY_SK, MIN(ATTY_ADD_DT) AS ATTY_ADD_DT
            FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY
            WHERE ATTY_REP_IND = 'Y'
              AND LOSS_PARTY_SK IN (SELECT LOSS_PARTY_SK FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE WHERE CLM_GRP_LEV_5_DC IN ('BI','UMBI') AND CUR_VER_IND = 'Y')
            GROUP BY 1
        ) PARTY ON PARTY.LOSS_PARTY_SK = EXPVER.LOSS_PARTY_SK AND PARTY.ATTY_ADD_DT <= EXPVER.XPO_ORIGL_CLS_DT
        LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WRK    -- exposure owner HR info at exposure original close
            ON RIGHT(EXPVER.XPO_OWN_EMP_NR,5) = WRK.WORKER_PARTY_ID
           AND EXPVER.XPO_ORIGL_CLS_DT >= WRK.VALID_FROM_TS AND EXPVER.XPO_ORIGL_CLS_DT < WRK.VALID_TO_TS
        LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WRK1   -- PCH HR info at loss original close
            ON RIGHT(LOSSVER.PRI_CLM_HND_EMP_NR,5) = WRK1.WORKER_PARTY_ID
           AND TO_DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS) >= WRK1.VALID_FROM_TS AND TO_DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS) < WRK1.VALID_TO_TS
    WHERE LOSSVER.CUR_VER_IND = 'Y'
        AND LOSSVER.LOSS_STATUS_DC IN ('CLOSE','RECLOSE')
        AND EXPVER.XPO_DRVD_STAT_DC IN ('CLOSED','RECLOSED')
        AND (
                (LOSSVER.PNC_LINE_OF_BUS_DC IN ('AUT','PERSONAL AUTO') AND WRK1.JOB_TITLE_DC IN ('Sr. Injury Adjuster','Injury Adjuster','Injury Examiner') AND EXPVER.CLM_GRP_LEV_5_DC IN ('BI','UMBI'))
             OR (LOSSVER.PNC_LINE_OF_BUS_DC IN ('HOMEOWNERS','RENTAL PROPERTY INSURANCE','RENTERS') AND WRK1.JOB_TITLE_DC ILIKE '%Examiner%' AND EXPVER.CLM_GRP_LEV_5_DC IN ('BODILY INJURY','MEDICAL PAYMENTS'))
            )
        AND LOSSVER.LOSS_NAT_CTGY_LOC_GRP_DC = 'COUNTRYWIDE'
        AND LOSSVER.LOSS_RPT_STAT_DC = 'LOSS'
        AND WRK1.ORGANIZATION_UNIT_NM NOT ILIKE '%NOBLR%'
        AND TO_DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS) >= DATE(YEAR(DATE(CURRENT_DATE()))-3 || '-01-01')
        AND DATEDIFF(DAY, WRK1.ORIGINAL_HIRE_DT, LAST_DAY(ADD_MONTHS(CURRENT_DATE,-1))) > 60
        AND (CASE WHEN SEGMENT IN ('AUTO EARLY SETTLEMENT') THEN DAYS_FNOL_ORIG_CLOSE <= 180
                  WHEN SEGMENT IN ('AUTO ATTORNEY_REPRESENTED','AUTO EXAMINER','AUTO UM-UIM') THEN DAYS_FNOL_ORIG_CLOSE <= 540
                  ELSE NULL END)
        AND SEGMENT IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (PARTITION BY SEGMENT, LOSSVER.PNC_LOSS_SK ORDER BY EXPVER.XPO_ORIGL_CLS_TS DESC) = 1
)
, INJ_INDEM AS (   -- Exclude indemnity paid on PIP and MP exposures
    SELECT A.PNC_LOSS_SK, SUM(NVL(A.ALLOC_STD_INDM_AMT,0)) AS ALL_NET_INDM_AMT
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION A
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E ON A.LOSS_EXPOSURE_SK = E.LOSS_EXPOSURE_SK AND E.CUR_VER_IND = 'Y'
    WHERE E.CLM_GRP_LEV_5_DC NOT IN ('PIP','MP') AND A.ALLOC_BNFT_RSN_LEV_5_DC = 'STANDARD INDEMNITY'
    GROUP BY 1
)
, INJ AS (
    SELECT M.AS_OF_DT, M.END_OF_MONTH_DT, M.LOB, M.SEGMENT,
           COUNT(DISTINCT M.PNC_LOSS_SK) AS CLAIM_CNT,
           SUM(I.ALL_NET_INDM_AMT)       AS STD_IND_AMT
    FROM INJ_MAIN M
        LEFT JOIN INJ_INDEM I ON M.PNC_LOSS_SK = I.PNC_LOSS_SK
    GROUP BY 1,2,3,4
)

/*======================== AUTO NON-INJURY (Complex + Core + Express) ========================*/
, NONINJ_MAIN AS (
    SELECT
        LOSSVER.PNC_LOSS_SK,
        DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS)           AS AS_OF_DT,
        LAST_DAY(DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS)) AS END_OF_MONTH_DT,
        'AUTO'                                      AS LOB,
        NVL(ALLC.NET_INDM_AMT,0)                    AS INDEM_PAID_TO_DATE,
        CASE WHEN WRK.JOB_TITLE_DC ILIKE 'Associate Auto Adjuster%' AND WRK.COST_CENTER_L11_TXT ILIKE ANY ('%AUTO NON INJURY%','%CLAIMS AUTO EXPRESS%') THEN 'AUTO EXPRESS'
             WHEN WRK.JOB_TITLE_DC IN ('Sr. Auto Adjuster') AND WRK.COST_CENTER_L11_TXT ILIKE ANY ('%AUTO NON INJURY%','%CLAIMS AUTO COMPLEX%') THEN 'AUTO COMPLEX'
             WHEN (WRK.JOB_TITLE_DC = 'Sr. Auto Adjuster' AND WRK.COST_CENTER_L11_TXT ILIKE '%ATF%') OR (WRK.JOB_TITLE_DC = 'Auto Adjuster' AND WRK.COST_CENTER_L11_TXT ILIKE ANY ('%AUTO NON INJURY%','%CLAIMS AUTO CORE%')) THEN 'AUTO CORE'
             ELSE NULL
        END AS SEGMENT,
        DATEDIFF(DAY, LOSSVER.FNOL_DT, TO_DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS)) AS DAYS_FNOL_TO_ORIGL_CLOSE
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS LOSSVER
        LEFT JOIN ALLOC_LOSS ALLC ON ALLC.PNC_LOSS_SK = LOSSVER.PNC_LOSS_SK
        INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WRK
            ON RIGHT(LOSSVER.PRI_CLM_HND_EMP_NR,5) = WRK.WORKER_PARTY_ID
           AND TO_DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS) >= WRK.VALID_FROM_TS AND TO_DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS) < WRK.VALID_TO_TS
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPVER ON LOSSVER.PNC_LOSS_SK = EXPVER.PNC_LOSS_SK AND EXPVER.CUR_VER_IND = 'Y'
        INNER JOIN XPO_STAT ON XPO_STAT.PNC_LOSS_SK = LOSSVER.PNC_LOSS_SK
    WHERE WRK.COST_CENTER_L11_TXT ILIKE ANY ('%AUTO NON INJURY%','%ATF%','%CLAIMS AUTO EXPRESS%','%CLAIMS AUTO CORE%','%CLAIMS AUTO COMPLEX%')
        AND LOSSVER.CUR_VER_IND = 'Y'
        AND LOSSVER.LOSS_STATUS_DC IN ('CLOSE','RECLOSE')
        AND LOSSVER.LOSS_RPT_STAT_DC = 'LOSS'
        AND XPO_STAT.ALL_XPO_STAT = 0
        AND LOSSVER.PNC_LINE_OF_BUS_DC IN ('AUT','PERSONAL AUTO')
        AND LOSSVER.LOSS_NAT_CTGY_LOC_GRP_DC = 'COUNTRYWIDE'
        AND WRK.ORGANIZATION_UNIT_NM NOT ILIKE '%NOBLR%'
        AND LOSSVER.LOSS_CAU_DC NOT IN ('GLASS DAMAGE ONLY')
        AND EXPVER.CLM_GRP_LEV_5_DC NOT IN ('BI','UMBI','BODILY INJURY','UM/UIM')
        AND TO_DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS) >= DATE(YEAR(DATE(CURRENT_DATE()))-3 || '-01-01')
        AND (CASE WHEN SEGMENT IN ('AUTO COMPLEX') THEN DAYS_FNOL_TO_ORIGL_CLOSE <= 75
                  ELSE DAYS_FNOL_TO_ORIGL_CLOSE <= 45 END)   -- cycle time update 2026/01/12
        AND (WRK.JOB_TITLE_DC IN ('Associate Auto Adjuster','Sr. Auto Adjuster','Auto Adjuster','Theft and Fire Adjuster') OR WRK.JOB_TITLE_DC ILIKE 'Associate Auto Adjuster%')
        AND DATEDIFF(DAY, WRK.ORIGINAL_HIRE_DT, LAST_DAY(ADD_MONTHS(CURRENT_DATE,-1))) > 60
    QUALIFY ROW_NUMBER() OVER (PARTITION BY SEGMENT, LOSSVER.PNC_LOSS_SK ORDER BY LOSSVER.LOSS_ORIGL_CLOSE_TS DESC) = 1
)
, NONINJ AS (
    SELECT AS_OF_DT, END_OF_MONTH_DT, LOB, SEGMENT,
           COUNT(DISTINCT PNC_LOSS_SK) AS CLAIM_CNT,
           SUM(INDEM_PAID_TO_DATE)     AS STD_IND_AMT
    FROM NONINJ_MAIN
    GROUP BY 1,2,3,4
)

/*======================== AUTO CAT (rolled into PROP DCT/CAT) ========================*/
, AUTO_CAT AS (
    SELECT
        DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS)           AS AS_OF_DT,
        LAST_DAY(DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS)) AS END_OF_MONTH_DT,
        'PROPERTY'                                  AS LOB,
        'PROP DCT/CAT'                              AS SEGMENT,
        LOSSVER.PNC_LOSS_SK,
        NVL(ALLC.NET_INDM_AMT,0)                    AS INDEM_PAID_TO_DATE
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS LOSSVER
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPVER ON LOSSVER.PNC_LOSS_SK = EXPVER.PNC_LOSS_SK AND EXPVER.CUR_VER_IND = 'Y'
        INNER JOIN XPO_STAT ON XPO_STAT.PNC_LOSS_SK = LOSSVER.PNC_LOSS_SK
        LEFT JOIN ALLOC_LOSS ALLC ON ALLC.PNC_LOSS_SK = LOSSVER.PNC_LOSS_SK
        INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WRK
            ON RIGHT(LOSSVER.PRI_CLM_HND_EMP_NR,5) = WRK.WORKER_PARTY_ID
           AND LOSSVER.LOSS_ORIGL_CLOSE_TS >= WRK.VALID_FROM_TS AND LOSSVER.LOSS_ORIGL_CLOSE_TS < WRK.VALID_TO_TS
    WHERE LOSSVER.CUR_VER_IND = 'Y'
        AND LOSSVER.LOSS_STATUS_DC IN ('CLOSE','RECLOSE')
        AND LOSSVER.LOSS_RPT_STAT_DC = 'LOSS'
        AND XPO_STAT.ALL_XPO_STAT = 0
        AND EXPVER.CLM_GRP_LEV_5_DC NOT IN ('BI','UMBI','BODILY INJURY','UM/UIM')
        AND LOSSVER.PNC_LINE_OF_BUS_DC IN ('AUT','PERSONAL AUTO')
        AND LOSSVER.LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
        AND LOSSVER.LOSS_CAU_DC NOT IN ('GLASS DAMAGE ONLY')
        AND WRK.ORGANIZATION_UNIT_NM NOT ILIKE '%NOBLR%'
        AND WRK.COST_CENTER_L11_TXT ILIKE '%Auto Claims Catastrophe%'
        AND WRK.JOB_TITLE_DC IN ('Sr. Auto Adjuster','Sr. Auto Adjuster - CAT Team')
        AND DATEDIFF(DAY, LOSSVER.FNOL_DT, DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS)) <= 60
        AND DATE(LOSSVER.LOSS_ORIGL_CLOSE_TS) >= DATE(YEAR(DATE(CURRENT_DATE()))-3 || '-01-01')
        AND DATEDIFF(DAY, WRK.ORIGINAL_HIRE_DT, LAST_DAY(ADD_MONTHS(CURRENT_DATE,-1))) > 60
    QUALIFY ROW_NUMBER() OVER (PARTITION BY LOSSVER.PNC_LOSS_SK ORDER BY LOSSVER.LOSS_ORIGL_CLOSE_TS DESC) = 1
)

/*======================== PROPERTY (DCT/CAT, Express, Core, Complex) ========================*/
-- One scan for DCT/CAT, Express and Core (previously 3 identical queries differing only by cost center).
-- Full column list + GROUP BY ALL kept on purpose so row grain is identical to the original.
, PROP_LOSS_BASE AS (
    SELECT
        L.PNC_LOSS_SK
        , L.NI_MBR_NR AS MEMBER_NUMBER
        , L.LOSS_RPT_SEQ_NR AS LOSS_NUMBER
        , L.LOSS_DT AS LOSS_DATE
        , L.FNOL_DT AS FNOL_DATE
        , DATE(L.LOSS_ORIGL_OPEN_TS) AS OPEN_DT
        , DATE(L.LOSS_ORIGL_CLOSE_TS) AS CLOSE_DT
        , DATE(L.LOSS_LATEST_CLOSE_TS) AS LATEST_CLOSE_DT
        , LAST_DAY(L.LOSS_ORIGL_CLOSE_TS) AS CLOSED_MONTH_END
        , L.LOSS_CAU_DC AS TYPE_OF_LOSS
        , L.LOSS_CAU_SUBTYP_DC AS SUBTYPE_OF_LOSS
        , L.CNTC_METH_DC AS CONTACT_METHOD
        , CASE WHEN L.PNC_LINE_OF_BUS_CD IN ('HOM','VPP','FLD','UMB','CPL','REN') THEN L.PNC_LINE_OF_BUS_CD
               WHEN L.PNC_LINE_OF_BUS_CD = 'FIR' THEN 'RPI'
               WHEN L.PNC_LINE_OF_BUS_CD = 'WIN' THEN 'WIND'
               WHEN L.PNC_LINE_OF_BUS_CD = 'PBO' THEN 'BOAT'
               ELSE L.PNC_LINE_OF_BUS_CD END AS LOB
        , P.BASE_LOC_CD AS BASE_LOCATION
        , L.LOSS_LOC_CD AS LOSS_LOCATION
        , LCUR.LOSS_STATUS_DC
        , L.SOURCE_SYSTEM
        , DATE(L.LOSS_ORIGL_CLOSE_TS) - L.FNOL_DT AS CYCLE_TIME_DAYS
        , MONTHS_BETWEEN(L.LOSS_ORIGL_CLOSE_TS, L.FNOL_DT) AS CYCLE_TIME_MONTHS
        , L.CAT_IND
        , L.CAT_CD
        , L.LOSS_SEVR_RTNG_CD AS SEVERITY_CODE
        , L.PRI_CLM_HND_EMP_NR AS HANDLER_EMP_NUMBER
        , L.PRI_CLM_HND_UNIT_MST_NM AS HANDLER_MST_NAME
        , L.PRI_CLM_HND_UNIT_NR AS HANDLER_UNIT_NUMBER
        , W.COST_CENTER_L11_TXT AS RESOURCE_LEVEL_11_TXT
        , W.COST_CENTER_L12_TXT AS RESOURCE_LEVEL_12_TXT
        , W.INDIV_FULL_NM AS HANDLER_FULL_NAME
        , W.JOB_TITLE_DC AS HANDLER_JOB_CLASS
        , W.MANAGER_LEVEL_NM AS MANAGER_NAME
        , W.MANAGER_LEVEL_ID AS MANAGER_EMP_NUMBER
        , W.DIRECTOR_LEVEL_NM AS DIRECTOR_NAME
        , W.EXEC_DIRECTOR_LEVEL_NM AS EXEC_DIRECTOR_NAME
        , L.PRI_CLM_HND_SUPL_NM AS SUPPLIER_NAME
        , CASE WHEN CORPOL.PROP_ITEM_CLASS_DC IS NULL THEN L.PNC_LINE_OF_BUS_CD ELSE CORPOL.PROP_ITEM_CLASS_DC END AS PROP_ITEM_CLASS_DC
        , CASE WHEN CORPOL.POL_FRM_CD IS NULL THEN L.PNC_LINE_OF_BUS_CD ELSE CORPOL.POL_FRM_CD END AS POL_FRM_CD
        , MAX(CASE WHEN LTR.OUTBD_CORSP_LTR_TMPLT_NM = 'Notification of Closure-S320' THEN 1 ELSE 0 END) AS S320_SENT
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS L
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LCUR ON L.PNC_LOSS_SK = LCUR.PNC_LOSS_SK
            AND LCUR.CUR_VER_IND = 'Y'
            AND LCUR.LOSS_STATUS_DC IN ('CLOSE','RECLOSE')
            AND LCUR.LOSS_RPT_STAT_DC = 'LOSS'
            AND LCUR.LOSS_OPEN_BY_MISTAKE_IND = 'N'
            AND LCUR.LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
            AND LCUR.PNC_LINE_OF_BUS_CD NOT IN ('AUT','-','FLD')
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY P ON LCUR.LOSS_POLICY_SK = P.LOSS_POLICY_SK
            AND P.BASE_LOC_DOM_FGN_LOC_DC = 'STATE SIDE' AND P.CUR_VER_IND = 'Y'
        INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT W ON W.WORKER_PARTY_ID = RIGHT(L.PRI_CLM_HND_EMP_NR,5)
            AND L.FACT_EFFECTIVE_TS >= W.VALID_FROM_TS AND L.FACT_EFFECTIVE_TS < W.VALID_TO_TS
            AND W.COST_CENTER_L11_TXT IN ('Property Claims Catastrophe','Property Express Teams','Property Core')
            AND DATEDIFF(DAY, W.ORIGINAL_HIRE_DT, LAST_DAY(ADD_MONTHS(CURRENT_DATE,-1))) > 60
        LEFT JOIN PPNCCWH.CWH_POLICY.SK_PROP_POLICY_VER_KEY_LEGACY_VW VW ON P.PNC_POLICY_VER_SK = VW.PNC_POLICY_VER_SK
        LEFT JOIN PPCDMDB.ADMIN.M_PPC_CS_PROP_CORE_POL CORPOL ON VW.SDS_POL_VER_SRG_KEY = CORPOL.POL_VER_SRG_KEY
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_OUTBD_CORSP LTR ON L.PNC_LOSS_SK = LTR.PNC_LOSS_SK AND LTR.OUTBD_CORSP_LTR_TMPLT_NM = 'Notification of Closure-S320'
    WHERE DATE(LCUR.LOSS_ORIGL_CLOSE_TS) >= DATE(YEAR(DATE(CURRENT_DATE()))-3 || '-01-01')
        AND L.LOSS_ORIGL_CLOSE_QTY > 0
    GROUP BY ALL
    HAVING CYCLE_TIME_DAYS <= 120
)

-- Property Complex: Field (not Large, <=120 days) and Large (hire >60 days, <=360 days) in ONE scan.
-- IS_LARGE is part of the GROUP BY so rows never merge across the two former UNION ALL branches.
, COMP_LOSS AS (
    SELECT
        L.PNC_LOSS_SK
        , L.NI_MBR_NR AS MEMBER_NUMBER
        , L.LOSS_RPT_SEQ_NR AS LOSS_NUMBER
        , L.LOSS_DT AS LOSS_DATE
        , L.FNOL_DT AS FNOL_DATE
        , DATE(L.LOSS_ORIGL_OPEN_TS) AS OPEN_DT
        , DATE(L.LOSS_ORIGL_CLOSE_TS) AS CLOSE_DT
        , DATE(L.LOSS_LATEST_CLOSE_TS) AS LATEST_CLOSE_DT
        , LAST_DAY(L.LOSS_ORIGL_CLOSE_TS) AS CLOSED_MONTH_END
        , L.LOSS_CAU_DC AS TYPE_OF_LOSS
        , L.LOSS_CAU_SUBTYP_DC AS SUBTYPE_OF_LOSS
        , L.CNTC_METH_DC AS CONTACT_METHOD
        , CASE WHEN L.PNC_LINE_OF_BUS_CD IN ('HOM','VPP','FLD','UMB','CPL','REN') THEN L.PNC_LINE_OF_BUS_CD
               WHEN L.PNC_LINE_OF_BUS_CD = 'FIR' THEN 'RPI'
               WHEN L.PNC_LINE_OF_BUS_CD = 'WIN' THEN 'WIND'
               WHEN L.PNC_LINE_OF_BUS_CD = 'PBO' THEN 'BOAT'
               ELSE L.PNC_LINE_OF_BUS_CD END AS LOB
        , P.BASE_LOC_CD AS BASE_LOCATION
        , L.LOSS_LOC_CD AS LOSS_LOCATION
        , LCUR.LOSS_STATUS_DC
        , L.SOURCE_SYSTEM
        , DATE(L.LOSS_ORIGL_CLOSE_TS) - L.FNOL_DT AS CYCLE_TIME_DAYS
        , MONTHS_BETWEEN(L.LOSS_ORIGL_CLOSE_TS, L.FNOL_DT) AS CYCLE_TIME_MONTHS
        , L.CAT_IND
        , L.CAT_CD
        , L.LOSS_SEVR_RTNG_CD AS SEVERITY_CODE
        , L.PRI_CLM_HND_EMP_NR AS HANDLER_EMP_NUMBER
        , L.PRI_CLM_HND_UNIT_MST_NM AS HANDLER_MST_NAME
        , L.PRI_CLM_HND_UNIT_NR AS HANDLER_UNIT_NUMBER
        , W.COST_CENTER_L11_TXT AS RESOURCE_LEVEL_11_TXT
        , W.COST_CENTER_L12_TXT AS RESOURCE_LEVEL_12_TXT
        , W.INDIV_FULL_NM AS HANDLER_FULL_NAME
        , W.JOB_TITLE_DC AS HANDLER_JOB_CLASS
        , W.MANAGER_LEVEL_NM AS MANAGER_NAME
        , W.MANAGER_LEVEL_ID AS MANAGER_EMP_NUMBER
        , W.DIRECTOR_LEVEL_NM AS DIRECTOR_NAME
        , W.EXEC_DIRECTOR_LEVEL_NM AS EXEC_DIRECTOR_NAME
        , L.PRI_CLM_HND_SUPL_NM AS SUPPLIER_NAME
        , UPPER(W.ORGANIZATION_UNIT_NM) LIKE '%LARGE%' AS IS_LARGE
        , CASE WHEN IS_LARGE THEN NVL(CORPOL.PROP_ITEM_CLASS_DC, L.PNC_LINE_OF_BUS_CD) ELSE CORPOL.PROP_ITEM_CLASS_DC END AS PROP_ITEM_CLASS_DC
        , CASE WHEN IS_LARGE THEN NVL(CORPOL.POL_FRM_CD, L.PNC_LINE_OF_BUS_CD)         ELSE CORPOL.POL_FRM_CD         END AS POL_FRM_CD
        , MAX(CASE WHEN LTR.OUTBD_CORSP_LTR_TMPLT_NM = 'Notification of Closure-S320' THEN 1 ELSE 0 END) AS S320_SENT
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS L
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LCUR ON L.PNC_LOSS_SK = LCUR.PNC_LOSS_SK
            AND LCUR.CUR_VER_IND = 'Y'
            AND LCUR.LOSS_STATUS_DC IN ('CLOSE','RECLOSE')
            AND LCUR.LOSS_RPT_STAT_DC = 'LOSS'
            AND LCUR.LOSS_OPEN_BY_MISTAKE_QTY = 0 AND LCUR.LOSS_OPEN_BY_MISTAKE_IND = 'N'
            AND LCUR.LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
            AND LCUR.PNC_LINE_OF_BUS_CD NOT IN ('AUT','-','FLD')
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY P ON LCUR.LOSS_POLICY_SK = P.LOSS_POLICY_SK
            AND P.BASE_LOC_DOM_FGN_LOC_DC = 'STATE SIDE' AND P.CUR_VER_IND = 'Y'
        INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT W ON W.WORKER_PARTY_ID = L.PRI_CLM_HND_EMP_NR
            AND L.FACT_EFFECTIVE_TS >= W.VALID_FROM_TS AND L.FACT_EFFECTIVE_TS < W.VALID_TO_TS
            AND W.COST_CENTER_L11_TXT = 'Property Complex'
            AND (
                    (UPPER(W.ORGANIZATION_UNIT_NM) LIKE '%FIELD%' AND UPPER(W.ORGANIZATION_UNIT_NM) NOT LIKE '%LARGE%')
                 OR (UPPER(W.ORGANIZATION_UNIT_NM) LIKE '%LARGE%' AND DATEDIFF(DAY, W.ORIGINAL_HIRE_DT, LAST_DAY(ADD_MONTHS(CURRENT_DATE,-1))) > 60)
                )
        LEFT JOIN PPNCCWH.CWH_POLICY.SK_PROP_POLICY_VER_KEY_LEGACY_VW VW ON P.PNC_POLICY_VER_SK = VW.PNC_POLICY_VER_SK
        LEFT JOIN PPCDMDB.ADMIN.M_PPC_CS_PROP_CORE_POL CORPOL ON VW.SDS_POL_VER_SRG_KEY = CORPOL.POL_VER_SRG_KEY
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_OUTBD_CORSP LTR ON L.PNC_LOSS_SK = LTR.PNC_LOSS_SK AND LTR.OUTBD_CORSP_LTR_TMPLT_NM = 'Notification of Closure-S320'
    WHERE DATE(LCUR.LOSS_ORIGL_CLOSE_TS) >= DATE(YEAR(DATE(CURRENT_DATE()))-3 || '-01-01')
        AND L.LOSS_ORIGL_CLOSE_QTY > 0
    GROUP BY ALL
    HAVING CYCLE_TIME_DAYS <= CASE WHEN IS_LARGE THEN 360 ELSE 120 END
)

-- All property loss rows, tagged with their segment (only the columns used downstream).
, PROP_LOSS_ALL AS (
    SELECT PNC_LOSS_SK, CLOSE_DT, CYCLE_TIME_DAYS, S320_SENT,
           CASE RESOURCE_LEVEL_11_TXT
                WHEN 'Property Claims Catastrophe' THEN 'PROP DCT/CAT'
                WHEN 'Property Express Teams'      THEN 'PROP EXPRESS'
                WHEN 'Property Core'               THEN 'PROP CORE'
           END AS SEG
    FROM PROP_LOSS_BASE
    UNION ALL
    SELECT PNC_LOSS_SK, CLOSE_DT, CYCLE_TIME_DAYS, S320_SENT, 'PROP COMPLEX' AS SEG
    FROM COMP_LOSS
)

-- "Digital / no-touch" claims to exclude (was computed 4x; logic independent of segment).
, DIG_BASE AS (
    SELECT E.PNC_LOSS_SK
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
        LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT EWR ON EWR.WORKER_PARTY_ID = E.XPO_ACT_AGT_EMP_NR
            AND E.FACT_EFFECTIVE_DT >= EWR.VALID_FROM_TS AND E.FACT_EFFECTIVE_DT < EWR.VALID_TO_TS
        INNER JOIN ALLOC_LOSS INDM ON E.PNC_LOSS_SK = INDM.PNC_LOSS_SK AND INDM.NET_INDM_AMT > 0
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS L ON E.PNC_LOSS_SK = L.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'
        INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT W ON W.WORKER_PARTY_ID = L.PRI_CLM_HND_EMP_NR
            AND L.FACT_EFFECTIVE_DT >= W.VALID_FROM_TS AND L.FACT_EFFECTIVE_DT < W.VALID_TO_TS
            AND W.COST_CENTER_L11_TXT = 'Property Express Teams'
    WHERE E.XPO_ORIGL_CLS_QTY > 0
        AND E.PNC_LOSS_SK IN (SELECT PNC_LOSS_SK FROM PROP_LOSS_ALL WHERE CYCLE_TIME_DAYS = 0)
        AND L.CNTC_METH_DC IN ('MOBILE','INTERNET')
        AND L.SOURCE_SYSTEM = 'CC'
        AND L.LOSS_STATUS_DC = 'CLOSE'
        AND TIMEDIFF('MINS', INDM.PMT, L.LOSS_ORIGL_CLOSE_TS) = 0
        -- no activities completed by a human
        AND NOT EXISTS (SELECT 1
                        FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ACTY A
                            INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR ON A.LOSS_ACTY_ACTN_AGNT_EMPL_ID = WR.WORKER_PARTY_ID
                                AND A.REC_EFF_DT >= WR.VALID_FROM_TS AND A.REC_EFF_DT < WR.VALID_TO_TS
                        WHERE A.LOSS_ACTY_ORIGL_CLOS_QTY > 0
                          AND A.PNC_LOSS_SK = L.PNC_LOSS_SK)
        -- no payments requested by a human
        AND NOT EXISTS (SELECT 1
                        FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION A
                            INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_DISBURSEMENT D ON A.LOSS_DISBURSEMENT_SK = D.LOSS_DISBURSEMENT_SK AND D.CUR_VER_IND = 'Y'
                            INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR ON D.DISB_REQ_BY_EMP_NR = WR.WORKER_PARTY_ID
                                AND D.DISB_REQ_DT >= WR.VALID_FROM_TS AND D.DISB_REQ_DT < WR.VALID_TO_TS
                        WHERE A.PNC_LOSS_SK = L.PNC_LOSS_SK)
    GROUP BY E.PNC_LOSS_SK, TIMEDIFF('MINS', INDM.PMT, L.LOSS_ORIGL_CLOSE_TS)
    HAVING SUM(CASE WHEN EWR.WORKER_PARTY_ID IS NULL THEN 1 ELSE 0 END) = COUNT(E.LOSS_EXPOSURE_SK)
)
, PROP_DIG AS (   -- per segment: digital claim that also has a 0-day cycle-time loss row in that segment
    SELECT DISTINCT PL.SEG, PL.PNC_LOSS_SK
    FROM PROP_LOSS_ALL PL
        INNER JOIN DIG_BASE D ON D.PNC_LOSS_SK = PL.PNC_LOSS_SK
    WHERE PL.CYCLE_TIME_DAYS = 0
)

-- Allocation x current disbursement, summed per loss once (was re-scanned per segment).
-- Allocation x current disbursement rows (row level, same as original), scanned once for all property segments.
, ALLOC_DISB AS (
    SELECT A.PNC_LOSS_SK, A.ALLOC_STD_INDM_AMT
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION A
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_DISBURSEMENT D ON A.LOSS_DISBURSEMENT_SK = D.LOSS_DISBURSEMENT_SK AND D.CUR_VER_IND = 'Y'
    WHERE A.PNC_LOSS_SK IN (SELECT PNC_LOSS_SK FROM PROP_LOSS_ALL)
)
-- Identical arithmetic to the original per-segment INDM CTE: SUM over (allocation x disbursement x LOSS rows).
, PROP_INDM AS (
    SELECT PL.SEG, PL.PNC_LOSS_SK, SUM(AD.ALLOC_STD_INDM_AMT) AS INDM
    FROM ALLOC_DISB AD
        INNER JOIN PROP_LOSS_ALL PL ON PL.PNC_LOSS_SK = AD.PNC_LOSS_SK
    GROUP BY 1,2
    HAVING SUM(AD.ALLOC_STD_INDM_AMT) > 0
)

-- PAID (has indemnity) + UNPAID (no indemnity, no S320 letter), excluding digital claims.
, PROP_FINAL AS (
    SELECT PL.SEG, PL.CLOSE_DT, PL.PNC_LOSS_SK, NVL(I.INDM,0) AS INDM
    FROM PROP_LOSS_ALL PL
        LEFT JOIN PROP_INDM I ON I.SEG = PL.SEG AND I.PNC_LOSS_SK = PL.PNC_LOSS_SK
        LEFT JOIN PROP_DIG  G ON G.SEG = PL.SEG AND G.PNC_LOSS_SK = PL.PNC_LOSS_SK
    WHERE G.PNC_LOSS_SK IS NULL
      AND (I.PNC_LOSS_SK IS NOT NULL OR PL.S320_SENT = 0)
)

, DCTCAT AS (
    SELECT AS_OF_DT, END_OF_MONTH_DT, LOB, SEGMENT,
           COUNT(DISTINCT PNC_LOSS_SK) AS CLAIM_CNT,
           SUM(INDEM_PAID_TO_DATE)     AS STD_IND_AMT
    FROM (
        SELECT * FROM AUTO_CAT
        UNION   -- removes dupes (kept as in original)
        SELECT CLOSE_DT, LAST_DAY(CLOSE_DT), 'PROPERTY', 'PROP DCT/CAT', PNC_LOSS_SK, INDM
        FROM PROP_FINAL
        WHERE SEG = 'PROP DCT/CAT'
    )
    GROUP BY 1,2,3,4
)
, PROP_SEGS AS (   -- PROP EXPRESS, PROP CORE, PROP COMPLEX
    SELECT CLOSE_DT AS AS_OF_DT,
           LAST_DAY(CLOSE_DT) AS END_OF_MONTH_DT,
           'PROPERTY' AS LOB,
           SEG AS SEGMENT,
           COUNT(DISTINCT PNC_LOSS_SK) AS CLAIM_CNT,
           SUM(INDM) AS STD_IND_AMT
    FROM PROP_FINAL
    WHERE SEG IN ('PROP EXPRESS','PROP CORE','PROP COMPLEX')
    GROUP BY 1,2,3,4
)

/*======================== CLAIM & INDEMNITY ROLL-UP ========================*/
, ALLIN AS (   -- segments are disjoint and already unique, so UNION ALL == UNION here
    SELECT * FROM FPI
    UNION ALL SELECT * FROM INJ
    UNION ALL SELECT * FROM NONINJ
    UNION ALL SELECT * FROM DCTCAT
    UNION ALL SELECT * FROM PROP_SEGS
)
, CLM_INDM AS (
    SELECT
        ADD_MONTHS(END_OF_MONTH_DT,1) AS AUDIT_MONTH_END_DT
        , LOB
        , SEGMENT
        , CASE WHEN LOB = 'AUTO' AND SEGMENT IN ('AUTO EXPRESS','AUTO CORE','AUTO COMPLEX') THEN 'AUTO NON-INJURY'
               WHEN LOB = 'AUTO' AND SEGMENT IN ('AUTO FIRST PARTY INJURY','AUTO ATTORNEY_REPRESENTED','AUTO EARLY SETTLEMENT','AUTO EXAMINER','AUTO UM-UIM') THEN 'AUTO INJURY'
               WHEN LOB = 'PROPERTY' AND SEGMENT IN ('PROP DCT/CAT','PROP EXPRESS','PROP CORE','PROP COMPLEX') THEN 'PROPERTY'
               ELSE NULL END AS AUDIT_LOB
        , SUM(CLAIM_CNT) AS CLAIM_CNT
        , SUM(STD_IND_AMT) AS STD_IND_AMT
        , NULL AS AUDIT_FILE_COMPL_IND
        , NULL AS AUDIT_DATA_DT
        , NULL AS AUDIT_FILE_ID
    FROM ALLIN
    WHERE AUDIT_LOB IS NOT NULL
    GROUP BY ALL
)

/*======================== RATING ========================*/
, AUDIT_RATING AS (
    SELECT
        AUDIT_NM, NI_MBR_NR, LOSS_RPT_NR, AUDIT_DATA_DT, AUDIT_FILE_ID, AUDIT_DATA_DSC_TXT, AUDIT_TYPE_NM,
        CLM_PRCS_AREA_NM, AUDIT_FILE_FOCUS_AREA_IND, AUDIT_RPT_IND, AUDIT_RPT_DT, AUDIT_FILE_COMPL_IND,
        AUDIT_FILE_DISQL_IND, XTRL_VEND_AUDIT_IND, CLBR_IND, AUDIT_FILE_SHDW_IND,
        RPLC_RTNG_QTY, NON_RPLC_RTNG_QTY, DOES_NOT_MEET_RTNG_QTY
    FROM PPNCSAM.RPT_CLAIMS.FC_RPT_CLM_CMPLI_AUDIT
    WHERE AUDIT_DATA_DT >= DATE(YEAR(DATE(CURRENT_DATE()))-3 || '-01-01')
        AND AUDIT_FILE_DISQL_IND = 'N'
        AND AUDIT_FILE_SHDW_IND = 'N'
        AND AUDIT_FILE_FOCUS_AREA_IND = 'N'
        AND FOLW_UP_FLG_IND = 'N'
        AND AUDIT_FILE_COMPL_IND = 'Y'
        AND XTRL_VEND_AUDIT_IND = 'N'
        AND NOT CONTAINS(UPPER(AUDIT_DATA_DSC_TXT), 'INACTIVE')
        AND NOT CONTAINS(UPPER(AUDIT_DATA_DSC_TXT), 'CAT')
        AND NOT CONTAINS(UPPER(AUDIT_DATA_DSC_TXT), 'TEST')
        AND NOT CONTAINS(UPPER(AUDIT_DATA_DSC_TXT), 'VALIDATE')
        AND NOT CONTAINS(UPPER(AUDIT_DATA_DSC_TXT), 'L&D')
        AND NOT CONTAINS(UPPER(AUDIT_DATA_DSC_TXT), 'SECONDARY')
        AND NOT CONTAINS(UPPER(AUDIT_DATA_DSC_TXT), 'CALIBRATION')
        AND NOT CONTAINS(UPPER(AUDIT_DATA_DSC_TXT), 'CERTIFICATION')
        AND NOT CONTAINS(UPPER(AUDIT_DATA_DSC_TXT), 'PILOT')
        AND (CONTAINS(UPPER(AUDIT_NM), 'ATTORNEY')
            OR CONTAINS(UPPER(AUDIT_NM), 'EARLY')
            OR CONTAINS(UPPER(AUDIT_NM), 'EXAMINER')
            OR CONTAINS(UPPER(AUDIT_NM), 'UM/UIM')
            OR CONTAINS(UPPER(AUDIT_NM), 'CORE')
            OR CONTAINS(UPPER(AUDIT_NM), 'COMPLEX')
            OR CONTAINS(UPPER(AUDIT_NM), 'EXPRESS')
            OR CONTAINS(UPPER(AUDIT_NM), 'DCT/CAT')
            OR CONTAINS(UPPER(AUDIT_NM), 'FIRST PARTY INJURY')
            OR CONTAINS(UPPER(AUDIT_NM), 'AUTO CAT TEAM'))
        AND NOT CONTAINS(UPPER(AUDIT_NM), 'LITIGATION') AND UPPER(CLM_PRCS_AREA_NM) <> 'LITIGATION'
        AND STARTSWITH(UPPER(AUDIT_NM), 'QIQA')
        AND UPPER(AUDIT_TYPE_NM) IN ('ACCURACY PROPERTY REVIEW','ACCURACY AUTO REVIEW')
)
, RATING AS (
    SELECT
        LAST_DAY(AUDIT_DATA_DT) AS AUDIT_MONTH_END_DT
        , CASE WHEN CONTAINS(UPPER(AUDIT_TYPE_NM), 'AUTO') AND NOT CONTAINS(UPPER(AUDIT_NM), 'CAT TEAM') THEN 'AUTO'
               WHEN ((CONTAINS(UPPER(AUDIT_TYPE_NM), 'PROPERTY')) OR (CONTAINS(UPPER(AUDIT_TYPE_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'CAT TEAM'))) THEN 'PROPERTY'
               ELSE NULL END AS LOB
        , CASE WHEN (CONTAINS(UPPER(AUDIT_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'ATTORNEY')) THEN 'AUTO ATTORNEY_REPRESENTED'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'EARLY')) THEN 'AUTO EARLY SETTLEMENT'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'EXAMINER')) THEN 'AUTO EXAMINER'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'UM/UIM')) THEN 'AUTO UM-UIM'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'FIRST PARTY INJURY')) THEN 'AUTO FIRST PARTY INJURY'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'CORE')) THEN 'AUTO CORE'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'COMPLEX')) THEN 'AUTO COMPLEX'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'EXPRESS')) THEN 'AUTO EXPRESS'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'PROPERTY') AND CONTAINS(UPPER(AUDIT_NM), 'COMPLEX')) THEN 'PROP COMPLEX'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'PROPERTY') AND CONTAINS(UPPER(AUDIT_NM), 'EXPRESS')) THEN 'PROP EXPRESS'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'PROPERTY') AND CONTAINS(UPPER(AUDIT_NM), 'CORE')) THEN 'PROP CORE'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'PROPERTY') AND CONTAINS(UPPER(AUDIT_NM), 'DCT/CAT')) THEN 'PROP DCT/CAT'
               WHEN (CONTAINS(UPPER(AUDIT_NM), 'AUTO') AND CONTAINS(UPPER(AUDIT_NM), 'CAT TEAM')) THEN 'PROP DCT/CAT'
               ELSE NULL END AS SEGMENT
        , CASE WHEN LOB = 'AUTO' AND SEGMENT IN ('AUTO EXPRESS','AUTO CORE','AUTO COMPLEX') THEN 'AUTO NON-INJURY'
               WHEN LOB = 'AUTO' AND SEGMENT IN ('AUTO FIRST PARTY INJURY','AUTO ATTORNEY_REPRESENTED','AUTO EARLY SETTLEMENT','AUTO EXAMINER','AUTO UM-UIM') THEN 'AUTO INJURY'
               WHEN LOB = 'PROPERTY' AND SEGMENT IN ('PROP DCT/CAT','PROP EXPRESS','PROP CORE','PROP COMPLEX') THEN 'PROPERTY'
               ELSE NULL END AS AUDIT_LOB
        , COUNT(AUDIT_FILE_COMPL_IND) AS AUDIT_FILE_COMPL_IND
        , AUDIT_DATA_DT
        , AUDIT_FILE_ID
        , SUM(RPLC_RTNG_QTY) AS RPLC_RTNG
        , SUM(NON_RPLC_RTNG_QTY) AS NON_RPLC_RTNG
        , SUM(DOES_NOT_MEET_RTNG_QTY) AS DOES_NOT_MEET_RTNG
    FROM AUDIT_RATING
    WHERE LOB IS NOT NULL AND SEGMENT IS NOT NULL AND AUDIT_LOB IS NOT NULL
    GROUP BY ALL
)

/*======================== COMBINE & SCORE (logic unchanged) ========================*/
, COMBINED AS (
    SELECT
        COALESCE(A.AUDIT_MONTH_END_DT, B.AUDIT_MONTH_END_DT) AS AUDIT_MONTH_END_DT
        , COALESCE(A.LOB, B.LOB) AS LOB
        , COALESCE(A.AUDIT_LOB, B.AUDIT_LOB) AS AUDIT_LOB
        , COALESCE(A.SEGMENT, B.SEGMENT) AS SEGMENT
        , B.AUDIT_FILE_COMPL_IND
        , B.AUDIT_DATA_DT
        , B.AUDIT_FILE_ID
        , NVL(B.RPLC_RTNG, 0) AS RPLC_RTNG
        , NVL(B.NON_RPLC_RTNG, 0) AS NON_RPLC_RTNG
        , NVL(B.DOES_NOT_MEET_RTNG, 0) AS DOES_NOT_MEET_RTNG
        , LAST_DAY(ADD_MONTHS(COALESCE(A.AUDIT_MONTH_END_DT, B.AUDIT_MONTH_END_DT),-1)) AS CLAIM_CLOSE_END_DT
        , NVL(A.CLAIM_CNT, 0) AS CLAIM_CNT
        , NVL(A.STD_IND_AMT, 0) AS STD_IND_AMT
    FROM CLM_INDM A
    FULL JOIN RATING B ON A.AUDIT_MONTH_END_DT = B.AUDIT_MONTH_END_DT AND A.LOB = B.LOB AND A.AUDIT_LOB = B.AUDIT_LOB AND A.SEGMENT = B.SEGMENT
)

, AGG_MONTHLY AS (
    SELECT
        LAST_DAY(DATE(CURRENT_DATE)) AS AUDIT_YTD_END_DT
        , AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT, AUDIT_FILE_COMPL_IND
        , SUM(RPLC_RTNG) AS RPLC_RTNG
        , SUM(NON_RPLC_RTNG) AS NON_RPLC_RTNG
        , SUM(DOES_NOT_MEET_RTNG) AS DOES_NOT_MEET_RTNG
        , SUM(CLAIM_CNT) AS CLAIM_CNT
        , SUM(STD_IND_AMT) AS STD_IND_AMT
    FROM COMBINED
    WHERE AUDIT_MONTH_END_DT BETWEEN DATE(YEAR(DATE(CURRENT_DATE)) || '-01-01') AND LAST_DAY(CURRENT_DATE())
    GROUP BY ALL
)

, AGG_YTD AS (
    SELECT
        AUDIT_YTD_END_DT, LOB, AUDIT_LOB, SEGMENT, AUDIT_FILE_COMPL_IND
        , SUM(RPLC_RTNG) AS TTL_RPLC_RTNG
        , SUM(NON_RPLC_RTNG) AS TTL_NON_RPLC_RTNG
        , SUM(DOES_NOT_MEET_RTNG) AS TTL_DOES_NOT_MEET_RTNG
        , AVG(CLAIM_CNT) AS AVG_CLAIM_CNT
        , AVG(STD_IND_AMT) AS AVG_STD_IND_AMT
    FROM AGG_MONTHLY
    GROUP BY ALL
)

, AGG_FINAL_PROP AS (
    SELECT
        AUDIT_YTD_END_DT, LOB, AUDIT_LOB, SEGMENT
        , TTL_RPLC_RTNG
        , TTL_NON_RPLC_RTNG
        , TTL_DOES_NOT_MEET_RTNG AS DOES_NOT_MEET_RTNG
        , AUDIT_FILE_COMPL_IND
        , CASE WHEN TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG > 0 THEN ((1/3)*(TTL_RPLC_RTNG/(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG)) - (2/3)*(TTL_DOES_NOT_MEET_RTNG/(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG)) + (2/3))*100 ELSE 0 END AS QI_RATING
        , CASE WHEN TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG > 0 THEN (TTL_DOES_NOT_MEET_RTNG / (TTL_DOES_NOT_MEET_RTNG+TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG)) ELSE 0 END AS DOES_NOT_MEET_RTNG_1
        , AVG_CLAIM_CNT
        , CASE WHEN SEGMENT = 'PROP EXPRESS' THEN 0.269398137106429
               WHEN SEGMENT = 'PROP CORE' THEN 0.20508939137991
               WHEN SEGMENT = 'PROP COMPLEX' THEN 0.230762723078122
               WHEN SEGMENT = 'PROP DCT/CAT' THEN 0.294760478279526
               ELSE 0 END AS CLM_PCT
        , AVG_STD_IND_AMT
        , CASE WHEN SEGMENT = 'PROP EXPRESS' THEN 0.269398137106429
               WHEN SEGMENT = 'PROP CORE' THEN 0.20508939137991
               WHEN SEGMENT = 'PROP COMPLEX' THEN 0.230762723078122
               WHEN SEGMENT = 'PROP DCT/CAT' THEN 0.294760478279526
               ELSE 0 END AS IND_PCT
        , (0.5*CLM_PCT + 0.5*IND_PCT)*QI_RATING AS WTD_QI_CONTRIBUTION
    FROM AGG_YTD
    WHERE AUDIT_LOB = 'PROPERTY'
)

, AGG_FINAL_NINJ AS (
    SELECT
        AUDIT_YTD_END_DT, LOB, AUDIT_LOB, SEGMENT
        , TTL_RPLC_RTNG
        , TTL_NON_RPLC_RTNG
        , TTL_DOES_NOT_MEET_RTNG AS DOES_NOT_MEET_RTNG
        , AUDIT_FILE_COMPL_IND
        , CASE WHEN TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG > 0 THEN ((1/3)*(TTL_RPLC_RTNG/(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG)) - (2/3)*(TTL_DOES_NOT_MEET_RTNG/(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG)) + (2/3))*100 ELSE 0 END AS QI_RATING
        , CASE WHEN TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG > 0 THEN (TTL_DOES_NOT_MEET_RTNG / (TTL_DOES_NOT_MEET_RTNG+TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG)) ELSE 0 END AS DOES_NOT_MEET_RTNG_1
        , AVG_CLAIM_CNT
        , CASE WHEN (SUM(AVG_CLAIM_CNT) OVER (PARTITION BY AUDIT_YTD_END_DT)) > 0 THEN AVG_CLAIM_CNT/(SUM(AVG_CLAIM_CNT) OVER (PARTITION BY AUDIT_YTD_END_DT)) ELSE 0 END AS CLM_PCT
        , AVG_STD_IND_AMT
        , CASE WHEN (SUM(AVG_STD_IND_AMT) OVER (PARTITION BY AUDIT_YTD_END_DT)) > 0 THEN AVG_STD_IND_AMT/(SUM(AVG_STD_IND_AMT) OVER (PARTITION BY AUDIT_YTD_END_DT)) ELSE 0 END AS IND_PCT
        , (0.5*CLM_PCT + 0.5*IND_PCT)*QI_RATING AS WTD_QI_CONTRIBUTION
    FROM AGG_YTD
    WHERE AUDIT_LOB = 'AUTO NON-INJURY'
)

, AGG_FINAL_INJ AS (
    SELECT
        AUDIT_YTD_END_DT, LOB, AUDIT_LOB, SEGMENT
        , TTL_RPLC_RTNG
        , TTL_NON_RPLC_RTNG
        , TTL_DOES_NOT_MEET_RTNG AS DOES_NOT_MEET_RTNG
        , AUDIT_FILE_COMPL_IND
        , CASE WHEN TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG > 0 THEN ((1/3)*(TTL_RPLC_RTNG/(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG)) - (2/3)*(TTL_DOES_NOT_MEET_RTNG/(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG)) + (2/3))*100 ELSE 0 END AS QI_RATING
        , CASE WHEN TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG > 0 THEN (TTL_DOES_NOT_MEET_RTNG / (TTL_DOES_NOT_MEET_RTNG+TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG)) ELSE 0 END AS DOES_NOT_MEET_RTNG_1
        , AVG_CLAIM_CNT
        , CASE WHEN (SUM(AVG_CLAIM_CNT) OVER (PARTITION BY AUDIT_YTD_END_DT)) > 0 THEN AVG_CLAIM_CNT/(SUM(AVG_CLAIM_CNT) OVER (PARTITION BY AUDIT_YTD_END_DT)) ELSE 0 END AS CLM_PCT
        , AVG_STD_IND_AMT
        , CASE WHEN (SUM(AVG_STD_IND_AMT) OVER (PARTITION BY AUDIT_YTD_END_DT)) > 0 THEN AVG_STD_IND_AMT/(SUM(AVG_STD_IND_AMT) OVER (PARTITION BY AUDIT_YTD_END_DT)) ELSE 0 END AS IND_PCT
        , (0.5*CLM_PCT + 0.5*IND_PCT)*QI_RATING AS WTD_QI_CONTRIBUTION
    FROM AGG_YTD
    WHERE AUDIT_LOB = 'AUTO INJURY'
)

, AGG_M_PROP AS (
    SELECT
        AUDIT_MONTH_END_DT
        , LOB
        , AUDIT_LOB
        , SUM(RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS RPLC_RTNG
        , SUM(NON_RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS NON_RPLC_RTNG
        , SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS DOES_NOT_MEET_RTNG
        , CASE WHEN (SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)) > 0 THEN (
              (1/3)*((SUM(RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))/(SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)))
            - (2/3)*((SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))/(SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)))
            + (2/3)
            )*100 ELSE 0 END AS QI_RATING
        , CASE WHEN (SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)) > 0 THEN (
              (SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))/((SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))+(SUM(NON_RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))+(SUM(RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)))) ELSE
              0 END AS DOES_NOT_MEET_RTNG_1
        , SUM(CLAIM_CNT) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS CLAIM_CNT
        , CASE WHEN SEGMENT = 'PROP EXPRESS' THEN 0.269398137106429
               WHEN SEGMENT = 'PROP CORE' THEN 0.20508939137991
               WHEN SEGMENT = 'PROP COMPLEX' THEN 0.230762723078122
               WHEN SEGMENT = 'PROP DCT/CAT' THEN 0.294760478279526
               ELSE 0 END AS CLM_PCT
        , SUM(STD_IND_AMT) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS STD_IND_AMT
        , CASE WHEN SEGMENT = 'PROP EXPRESS' THEN 0.269398137106429
               WHEN SEGMENT = 'PROP CORE' THEN 0.20508939137991
               WHEN SEGMENT = 'PROP COMPLEX' THEN 0.230762723078122
               WHEN SEGMENT = 'PROP DCT/CAT' THEN 0.294760478279526
               ELSE 0 END AS IND_PCT
        , (0.5*CLM_PCT + 0.5*IND_PCT)*QI_RATING AS WTD_QI_CONTRIBUTION
        , SEGMENT
        , AUDIT_FILE_COMPL_IND
    FROM COMBINED
    WHERE AUDIT_MONTH_END_DT BETWEEN ADD_MONTHS(LAST_DAY(DATE(CURRENT_DATE)),-12) AND LAST_DAY(DATE(CURRENT_DATE))
      AND AUDIT_LOB = 'PROPERTY'
)

, AGG_M_NINJ AS (
    SELECT
        AUDIT_MONTH_END_DT
        , LOB
        , AUDIT_LOB
        , SUM(RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS RPLC_RTNG
        , SUM(NON_RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS NON_RPLC_RTNG
        , SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS DOES_NOT_MEET_RTNG
        , CASE WHEN (SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)) > 0 THEN (
              (1/3)*((SUM(RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))/(SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)))
            - (2/3)*((SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))/(SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)))
            + (2/3)
            )*100 ELSE 0 END AS QI_RATING
        , CASE WHEN (SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)) > 0 THEN (
              (SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))/((SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))+(SUM(NON_RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))+(SUM(RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)))) ELSE
              0 END AS DOES_NOT_MEET_RTNG_1
        , SUM(CLAIM_CNT) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS CLAIM_CNT
        , CASE WHEN (SUM(CLAIM_CNT) OVER (PARTITION BY AUDIT_MONTH_END_DT)) > 0 THEN CLAIM_CNT/(SUM(CLAIM_CNT) OVER (PARTITION BY AUDIT_MONTH_END_DT)) ELSE 0 END AS CLM_PCT
        , SUM(STD_IND_AMT) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS STD_IND_AMT
        , CASE WHEN (SUM(STD_IND_AMT) OVER (PARTITION BY AUDIT_MONTH_END_DT)) > 0 THEN STD_IND_AMT/(SUM(STD_IND_AMT) OVER (PARTITION BY AUDIT_MONTH_END_DT)) ELSE 0 END AS IND_PCT
        , (0.5*CLM_PCT + 0.5*IND_PCT)*QI_RATING AS WTD_QI_CONTRIBUTION
        , SEGMENT
        , AUDIT_FILE_COMPL_IND
    FROM COMBINED
    WHERE AUDIT_MONTH_END_DT BETWEEN ADD_MONTHS(LAST_DAY(DATE(CURRENT_DATE)),-12) AND LAST_DAY(DATE(CURRENT_DATE))
      AND AUDIT_LOB = 'AUTO NON-INJURY'
)

, AGG_M_INJ AS (
    SELECT
        AUDIT_MONTH_END_DT
        , LOB
        , AUDIT_LOB
        , SUM(RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS RPLC_RTNG
        , SUM(NON_RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS NON_RPLC_RTNG
        , SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS DOES_NOT_MEET_RTNG
        , CASE WHEN (SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)) > 0 THEN (
              (1/3)*((SUM(RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))/(SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)))
            - (2/3)*((SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))/(SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)))
            + (2/3)
            )*100 ELSE 0 END AS QI_RATING
        , CASE WHEN (SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)) > 0 THEN (
              (SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))/((SUM(DOES_NOT_MEET_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))+(SUM(NON_RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT))+(SUM(RPLC_RTNG) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT)))) ELSE
              0 END AS DOES_NOT_MEET_RTNG_1
        , SUM(CLAIM_CNT) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS CLAIM_CNT
        , CASE WHEN (SUM(CLAIM_CNT) OVER (PARTITION BY AUDIT_MONTH_END_DT)) > 0 THEN CLAIM_CNT/(SUM(CLAIM_CNT) OVER (PARTITION BY AUDIT_MONTH_END_DT)) ELSE 0 END AS CLM_PCT
        , SUM(STD_IND_AMT) OVER (PARTITION BY AUDIT_MONTH_END_DT, LOB, AUDIT_LOB, SEGMENT) AS STD_IND_AMT
        , CASE WHEN (SUM(STD_IND_AMT) OVER (PARTITION BY AUDIT_MONTH_END_DT)) > 0 THEN STD_IND_AMT/(SUM(STD_IND_AMT) OVER (PARTITION BY AUDIT_MONTH_END_DT)) ELSE 0 END AS IND_PCT
        , (0.5*CLM_PCT + 0.5*IND_PCT)*QI_RATING AS WTD_QI_CONTRIBUTION
        , SEGMENT
        , AUDIT_FILE_COMPL_IND
    FROM COMBINED
    WHERE AUDIT_MONTH_END_DT BETWEEN ADD_MONTHS(LAST_DAY(DATE(CURRENT_DATE)),-12) AND LAST_DAY(DATE(CURRENT_DATE))
      AND AUDIT_LOB = 'AUTO INJURY'
)

----------------- Consolidated QI score -----------------
, LOB_MONTHLY_SCORES AS (
    SELECT AUDIT_MONTH_END_DT AS REPORT_MONTH, 'Property' AS LOB,
           SUM(AUDIT_FILE_COMPL_IND) AS AUDIT_FILE_COMPL_IND,
           SUM(DISTINCT RPLC_RTNG) AS RPLC_RTNG, SUM(DISTINCT NON_RPLC_RTNG) AS NON_RPLC_RTNG, SUM(DISTINCT DOES_NOT_MEET_RTNG) AS DOES_NOT_MEET_RTNG,
           AVG(QI_RATING) AS QI_SCORE,
           ROUND(SUM(DISTINCT DOES_NOT_MEET_RTNG) / NULLIF(SUM(DISTINCT RPLC_RTNG)+SUM(DISTINCT NON_RPLC_RTNG)+SUM(DISTINCT DOES_NOT_MEET_RTNG),0)*100,1) AS DNM_RATING
    FROM AGG_M_PROP
    GROUP BY 1, 2
    UNION ALL
    -- Non-Injury / Injury: pooled file counts (was AVG of row ratings incl. zero rows + SUM(DISTINCT))
    SELECT REPORT_MONTH, 'Auto Non-Injury' AS LOB,
           AUDIT_FILE_COMPL_IND, RPLC_RTNG, NON_RPLC_RTNG, DOES_NOT_MEET_RTNG,
           ((1/3)*RPLC_RTNG/NULLIF(AUDIT_FILE_COMPL_IND,0) - (2/3)*DOES_NOT_MEET_RTNG/NULLIF(AUDIT_FILE_COMPL_IND,0) + (2/3))*100 AS QI_SCORE,
           ROUND(DOES_NOT_MEET_RTNG/NULLIF(AUDIT_FILE_COMPL_IND,0)*100,1) AS DNM_RATING
    FROM (
        SELECT AUDIT_MONTH_END_DT AS REPORT_MONTH,
               SUM(RPLC_RTNG) AS RPLC_RTNG, SUM(NON_RPLC_RTNG) AS NON_RPLC_RTNG, SUM(DOES_NOT_MEET_RTNG) AS DOES_NOT_MEET_RTNG,
               SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) AS AUDIT_FILE_COMPL_IND   -- completed file reviews
        FROM COMBINED
        WHERE AUDIT_MONTH_END_DT BETWEEN ADD_MONTHS(LAST_DAY(DATE(CURRENT_DATE)),-12) AND LAST_DAY(DATE(CURRENT_DATE))
          AND AUDIT_LOB = 'AUTO NON-INJURY'
        GROUP BY 1
    )
    UNION ALL
    SELECT REPORT_MONTH, 'Auto Injury' AS LOB,
           AUDIT_FILE_COMPL_IND, RPLC_RTNG, NON_RPLC_RTNG, DOES_NOT_MEET_RTNG,
           ((1/3)*RPLC_RTNG/NULLIF(AUDIT_FILE_COMPL_IND,0) - (2/3)*DOES_NOT_MEET_RTNG/NULLIF(AUDIT_FILE_COMPL_IND,0) + (2/3))*100 AS QI_SCORE,
           ROUND(DOES_NOT_MEET_RTNG/NULLIF(AUDIT_FILE_COMPL_IND,0)*100,1) AS DNM_RATING
    FROM (
        SELECT AUDIT_MONTH_END_DT AS REPORT_MONTH,
               SUM(RPLC_RTNG) AS RPLC_RTNG, SUM(NON_RPLC_RTNG) AS NON_RPLC_RTNG, SUM(DOES_NOT_MEET_RTNG) AS DOES_NOT_MEET_RTNG,
               SUM(RPLC_RTNG+NON_RPLC_RTNG+DOES_NOT_MEET_RTNG) AS AUDIT_FILE_COMPL_IND   -- completed file reviews
        FROM COMBINED
        WHERE AUDIT_MONTH_END_DT BETWEEN ADD_MONTHS(LAST_DAY(DATE(CURRENT_DATE)),-12) AND LAST_DAY(DATE(CURRENT_DATE))
          AND AUDIT_LOB = 'AUTO INJURY'
        GROUP BY 1
    )
)

, LOB_YTD_SCORES AS (
    SELECT AUDIT_YTD_END_DT AS REPORT_MONTH, 'Property' AS LOB,
           SUM(AUDIT_FILE_COMPL_IND) AS AUDIT_FILE_COMPL_IND,
           SUM(WTD_QI_CONTRIBUTION) AS YTD_SCORE,
           SUM(DISTINCT TTL_RPLC_RTNG) AS TTL_RPLC_RTNG, SUM(DISTINCT TTL_NON_RPLC_RTNG) AS TTL_NON_RPLC_RTNG, SUM(DISTINCT DOES_NOT_MEET_RTNG) AS DOES_NOT_MEET_RTNG,
           ROUND(SUM(DISTINCT DOES_NOT_MEET_RTNG) / NULLIF(SUM(DISTINCT TTL_RPLC_RTNG)+SUM(DISTINCT TTL_NON_RPLC_RTNG)+SUM(DISTINCT DOES_NOT_MEET_RTNG),0)*100,1) AS YTD_DNM_RATING
    FROM AGG_FINAL_PROP
    GROUP BY 1, 2
    UNION ALL
    -- Non-Injury / Injury: pooled YTD file counts (was AVG of row ratings incl. zero rows + SUM(DISTINCT))
    SELECT AUDIT_YTD_END_DT AS REPORT_MONTH, 'Auto Non-Injury' AS LOB,
           SUM(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG) AS AUDIT_FILE_COMPL_IND,
           ((1/3)*SUM(TTL_RPLC_RTNG)/NULLIF(SUM(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG),0)
            - (2/3)*SUM(TTL_DOES_NOT_MEET_RTNG)/NULLIF(SUM(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG),0)
            + (2/3))*100 AS YTD_SCORE,
           SUM(TTL_RPLC_RTNG) AS TTL_RPLC_RTNG, SUM(TTL_NON_RPLC_RTNG) AS TTL_NON_RPLC_RTNG, SUM(TTL_DOES_NOT_MEET_RTNG) AS DOES_NOT_MEET_RTNG,
           ROUND(SUM(TTL_DOES_NOT_MEET_RTNG)/NULLIF(SUM(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG),0)*100,1) AS YTD_DNM_RATING
    FROM AGG_YTD
    WHERE AUDIT_LOB = 'AUTO NON-INJURY'
    GROUP BY 1
    UNION ALL
    SELECT AUDIT_YTD_END_DT AS REPORT_MONTH, 'Auto Injury' AS LOB,
           SUM(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG) AS AUDIT_FILE_COMPL_IND,
           ((1/3)*SUM(TTL_RPLC_RTNG)/NULLIF(SUM(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG),0)
            - (2/3)*SUM(TTL_DOES_NOT_MEET_RTNG)/NULLIF(SUM(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG),0)
            + (2/3))*100 AS YTD_SCORE,
           SUM(TTL_RPLC_RTNG) AS TTL_RPLC_RTNG, SUM(TTL_NON_RPLC_RTNG) AS TTL_NON_RPLC_RTNG, SUM(TTL_DOES_NOT_MEET_RTNG) AS DOES_NOT_MEET_RTNG,
           ROUND(SUM(TTL_DOES_NOT_MEET_RTNG)/NULLIF(SUM(TTL_RPLC_RTNG+TTL_NON_RPLC_RTNG+TTL_DOES_NOT_MEET_RTNG),0)*100,1) AS YTD_DNM_RATING
    FROM AGG_YTD
    WHERE AUDIT_LOB = 'AUTO INJURY'
    GROUP BY 1
)

, QI_FINAL_METRICS AS (
    SELECT
        CURR.LOB AS CC_L11_GRP,
        CURR.REPORT_MONTH AS EOM_DATE,
        CURR.AUDIT_FILE_COMPL_IND,
        CURR.RPLC_RTNG, CURR.NON_RPLC_RTNG, CURR.DOES_NOT_MEET_RTNG,
        CURR.QI_SCORE AS LATEST_MONTH_QI_RATING,
        YTD.YTD_SCORE AS YTD_QI_RATING,
        PM.REPORT_MONTH AS PREV_MONTH,
        PM.QI_SCORE AS PREV_MONTH_SCORE,
        (CURR.QI_SCORE - PM.QI_SCORE) AS MOM_QI_CHANGE,
        PY.REPORT_MONTH AS PREV_YEAR_MONTH,
        PY.QI_SCORE AS PREV_YEAR_SCORE,
        (CURR.QI_SCORE - PY.QI_SCORE) AS YOY_QI_CHANGE,
        CURR.DNM_RATING AS LATEST_MONTH_DNM_PERCENT,
        YTD.YTD_DNM_RATING AS YTD_DNM_PERCENTAGE,
        (CURR.DNM_RATING - PM.DNM_RATING) AS MOM_DNM_CHANGE,
        (CURR.DNM_RATING - PY.DNM_RATING) AS YOY_DNM_CHANGE
    FROM LOB_MONTHLY_SCORES CURR
        LEFT JOIN LOB_YTD_SCORES YTD ON CURR.LOB = YTD.LOB AND CURR.REPORT_MONTH = YTD.REPORT_MONTH
        LEFT JOIN LOB_MONTHLY_SCORES PM ON PM.LOB = CURR.LOB AND PM.REPORT_MONTH = LAST_DAY(DATEADD('month', -1, CURR.REPORT_MONTH))
        LEFT JOIN LOB_MONTHLY_SCORES PY ON PY.LOB = CURR.LOB AND PY.REPORT_MONTH = LAST_DAY(DATEADD('year', -1, CURR.REPORT_MONTH))
    WHERE CURR.REPORT_MONTH = (SELECT MAX(REPORT_MONTH) FROM LOB_MONTHLY_SCORES)
)


---------------------------Property Metrics from Jason query------------------------
,  PEND AS (
    SELECT 
            P.LOSS_EXPOSURE_VER_SK,
            P.XPO_PND_QTY,
            E.XPO_OWN_EMP_NR,
            P.AS_OF_DT,
            CASE WHEN E.CLM_GRP_LEV_5_DC IN ('COLL','COMP X GLASS','PD','UMPD','RR') AND L.CAT_IND = 'N' AND L.PNC_LINE_OF_BUS_DC IN ('PERSONAL AUTO') AND L.LOSS_DOM_FGN_LOC_DC <> 'FOREIGN' THEN 'xINJ' 
                WHEN L.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO') THEN 'PROP' END AS LOB
    FROM PPNCCWH.CWH_CLAIMS.FC_LOSS_EXPOSURE_PEND_DAY P
    INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E ON E.LOSS_EXPOSURE_VER_SK = P.LOSS_EXPOSURE_VER_SK
    INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS L ON L.LOSS_VER_SK = P.LOSS_VER_SK 

    WHERE P.AS_OF_DT >= TRUNC(ADD_MONTHS(CURRENT_DATE,-13),'MONTH')
    GROUP BY ALL
        )

, MAX_PEND_DATE AS (
    SELECT MAX(AS_OF_DT) AS MAX_AS_OF_DT
    FROM PEND
)

, PROP_MOM_PEND_CALC AS (
    SELECT
        LOB,
        AS_OF_DT,
        SUM(XPO_PND_QTY) AS PEND
        , ROUND(((PEND - LAG(PEND) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)) ) / NULLIF(LAG(PEND) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)), 0)*100),1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng
    FROM PEND
    CROSS JOIN MAX_PEND_DATE
    WHERE AS_OF_DT IN (
        MAX_AS_OF_DT,
        ADD_MONTHS(MAX_AS_OF_DT, -1)
        )
        AND LOB = 'PROP'
    GROUP BY ALL
)

, PROP_YOY_PEND_CALC AS (
    SELECT
        AS_OF_DT,
        SUM(XPO_PND_QTY) AS PEND
        , NULL AS MoM_Pct_Chng
        , ROUND(((PEND - LAG(PEND) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)) ) / NULLIF(LAG(PEND) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)), 0)*100),1) AS YoY_Pct_Chng

    FROM PEND
    CROSS JOIN MAX_PEND_DATE
    WHERE AS_OF_DT IN (
        MAX_AS_OF_DT,
        DATEADD(year, -1, MAX_AS_OF_DT)
        )
        AND LOB = 'PROP'

    GROUP BY ALL
)



, PROP_MOM_PEND_PER_ADJ_CALC AS (
    SELECT
        AS_OF_DT
        , ROUND(COUNT(DISTINCT LOSS_EXPOSURE_VER_SK)/COUNT(DISTINCT XPO_OWN_EMP_NR)) AS PEND_PER
        , ROUND(((PEND_PER - LAG(PEND_PER) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)) ) / NULLIF(LAG(PEND_PER) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)), 0)*100),1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng
    FROM PEND
    CROSS JOIN MAX_PEND_DATE
    WHERE AS_OF_DT IN (
        MAX_AS_OF_DT,
        ADD_MONTHS(MAX_AS_OF_DT, -1)
    )
        AND LOB = 'PROP'

    GROUP BY ALL
)

, PROP_YOY_PEND_PER_ADJ_CALC AS (
    SELECT
        AS_OF_DT
        , ROUND(COUNT(DISTINCT LOSS_EXPOSURE_VER_SK)/COUNT(DISTINCT XPO_OWN_EMP_NR)) AS PEND_PER
        , NULL AS MoM_Pct_Chng
        , ROUND(((PEND_PER - LAG(PEND_PER) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)) ) / NULLIF(LAG(PEND_PER) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)), 0)*100),1) AS YoY_Pct_Chng

    FROM PEND
    CROSS JOIN MAX_PEND_DATE
    WHERE AS_OF_DT IN (
        MAX_AS_OF_DT,
        DATEADD(year, -1, MAX_AS_OF_DT)
        )
        AND LOB = 'PROP'

    GROUP BY ALL
)



,PROP_COV_CLMT AS (
    SELECT
        INC.FIN_PRCS_CYCLE_DT AS LST_DT
        , CASE WHEN INC.STD_COV_CTGY_DC IN ('PHYDEQ','PHYDAO','PHYDAO','PHYDFR') AND INC.PNC_LINE_OF_BUS_DC = 'HOM' THEN 'PHYD'
          WHEN E.CLM_GRP_LEV_5_DC IN ('COLL','COMP X GLASS','PD','UMPD','RR') THEN 'MD'
          WHEN INC.PNC_LINE_OF_BUS_DC = 'AUT' AND INC.ACTR_COV_DC IN ('BI','RBI','UMBI') THEN 'BI/UMBI'
          ELSE 'OTHER' END AS EXPOTYPE
          , L.LOSS_CAU_DC
          ,CONCAT(LPAD(L.NI_MBR_NR,9,0),'-', LPAD(L.LOSS_RPT_SEQ_NR,3,0)) AS CLM_NUM
          , L.LOSS_CAU_SUBTYP_DC
          , L.CLM_EVNT_NM
          , L.LOSS_LOC_CD
          , L.LOSS_SEVR_RTNG_CD
          , L.LOSS_DT
        , SUM(INC.CLMT_INC_DAY_ORIGL_OPEN_QTY) AS OPEN
        , SUM(INC.CLMT_INC_DAY_FST_CWP_QTY) AS FCWP
        , SUM(INC.CLMT_INC_DAY_INDM_NET_SALV_SBRO) AS NET_INDM
        -- , ROUND(NET_INDM / FCWP) AS NET_SEVERITY_MTD --- CREATE IN TABLEAU
        
    FROM PPNCCWH.CWH_FINANCIALS.FC_FIN_INC_CLT_DAY INC
    LEFT JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE E ON INC.LOSS_EXPOSURE_SK = E.LOSS_EXPOSURE_SK AND E.CUR_VER_IND = 'Y'
    LEFT JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS L ON INC.PNC_LOSS_SK = L.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'
    WHERE INC.FIN_PRCS_CYCLE_DT >= DATE(YEAR(CURRENT_DATE)-2 || '-01-01')
        AND INC.PNC_LINE_OF_BUS_DC IN ('HOM','AUT')
        AND (INC.ACTR_COV_DC IN ('RBI','BI') OR E.CLM_GRP_LEV_5_DC IN ('COLL','COMP X GLASS','PD','UMPD','RR','UMBI') OR INC.STD_COV_CTGY_DC IN ('PHYDEQ','PHYDAO','PHYDAO','PHYDFR'))
        AND L.CAT_IND = 'N'
        AND EXPOTYPE = 'PHYD'
    GROUP BY ALL
    )

, PROP_MAX_LST_DT AS (
    SELECT
        MAX(LST_DT::DATE) AS MAX_LST_DT
    FROM PROP_COV_CLMT
)

, PROP_COMPARISON_DTS AS (
    SELECT
        D.MAX_LST_DT

        , (
            SELECT MAX(P.LST_DT::DATE)
            FROM PROP_COV_CLMT P
            WHERE P.LST_DT::DATE <= ADD_MONTHS(D.MAX_LST_DT, -1)
              AND P.LST_DT::DATE >= DATE_TRUNC(
                    'MONTH',
                    ADD_MONTHS(D.MAX_LST_DT, -1)
                  )
          ) AS MOM_LST_DT

        , (
            SELECT MAX(P.LST_DT::DATE)
            FROM PROP_COV_CLMT P
            WHERE P.LST_DT::DATE <= ADD_MONTHS(D.MAX_LST_DT, -12)
              AND P.LST_DT::DATE >= DATE_TRUNC(
                    'MONTH',
                    ADD_MONTHS(D.MAX_LST_DT, -12)
                  )
          ) AS YOY_LST_DT

    FROM PROP_MAX_LST_DT D
)



, PROP_MOM_NET_SEV_CALC AS (
    SELECT
        LAST_DAY(P.LST_DT::DATE) AS END_OF_MONTH
        , ROUND(SUM(NET_INDM) / SUM(FCWP)) AS NET_SEVERITY
        , ROUND(((NET_SEVERITY - LAG(NET_SEVERITY) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)) ) / NULLIF(LAG(NET_SEVERITY) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)), 0)*100),1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng

    FROM PROP_COV_CLMT P
    CROSS JOIN PROP_COMPARISON_DTS D
    WHERE (
            P.LST_DT::DATE >= DATE_TRUNC('MONTH', D.MAX_LST_DT)
            AND P.LST_DT::DATE <= D.MAX_LST_DT
            )
        OR
            (P.LST_DT::DATE >= DATE_TRUNC('MONTH', D.MOM_LST_DT)
        AND P.LST_DT::DATE <= D.MOM_LST_DT
            )
    GROUP BY ALL
)

, PROP_YOY_NET_SEV_CALC AS (
    SELECT
        LAST_DAY(P.LST_DT::DATE) AS END_OF_MONTH
        , ROUND(SUM(NET_INDM) / SUM(FCWP)) AS NET_SEVERITY
        , NULL AS MoM_Pct_Chng
        , ROUND(((NET_SEVERITY - LAG(NET_SEVERITY) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)) ) / NULLIF(LAG(NET_SEVERITY) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)), 0)*100),1) AS YoY_Pct_Chng

    FROM PROP_COV_CLMT P
    CROSS JOIN PROP_COMPARISON_DTS D
    WHERE
    (
        P.LST_DT::DATE >= DATE_TRUNC('MONTH', D.MAX_LST_DT)
        AND P.LST_DT::DATE <= D.MAX_LST_DT
    )
    OR
    (
        P.LST_DT::DATE >= DATE_TRUNC('MONTH', D.YOY_LST_DT)
        AND P.LST_DT::DATE <= D.YOY_LST_DT
    )
    GROUP BY ALL
)

, PROP_YTD_NET_SEV_YOY AS (
    SELECT *
    FROM (
    SELECT
        YEAR(LST_DT) AS END_OF_MONTH
        , ROUND(SUM(NET_INDM) / SUM(FCWP)) AS NET_SEVERITY
        , ROUND(((NET_SEVERITY - LAG(NET_SEVERITY) OVER (ORDER BY END_OF_MONTH) ) / NULLIF(LAG(NET_SEVERITY) OVER (ORDER BY END_OF_MONTH), 0)*100),1) AS YoY_Pct_Chng

    FROM PROP_COV_CLMT 
    WHERE (LST_DT >= DATE_TRUNC('year', CURRENT_DATE)
            AND LST_DT <= LAST_DAY(DATE_TRUNC('month', CURRENT_DATE)))
            
            OR
            
            (LST_DT >= DATE_TRUNC('year', DATEADD(year,-1,CURRENT_DATE))
            AND LST_DT <= LAST_DAY(DATEADD(year,-1, DATE_TRUNC('month', CURRENT_DATE)))    )
    GROUP BY ALL
    )
    WHERE END_OF_MONTH = YEAR(CURRENT_DATE)

)

, PROP_MOM_OPENS_CALC AS (
    SELECT
        LAST_DAY(P.LST_DT::DATE) AS END_OF_MONTH
        , SUM(OPEN) AS OPENS
        , ROUND(((OPENS - LAG(OPENS) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)) ) / NULLIF(LAG(OPENS) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)), 0)*100),1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng

    FROM PROP_COV_CLMT P
    CROSS JOIN PROP_COMPARISON_DTS D

    WHERE (
            P.LST_DT::DATE >= DATE_TRUNC('MONTH', D.MAX_LST_DT)
            AND P.LST_DT::DATE <= D.MAX_LST_DT
            )
        OR
            (P.LST_DT::DATE >= DATE_TRUNC('MONTH', D.MOM_LST_DT)
        AND P.LST_DT::DATE <= D.MOM_LST_DT
            )
    GROUP BY ALL
)

, PROP_YOY_OPENS_CALC AS (
    SELECT
        LAST_DAY(P.LST_DT::DATE) AS END_OF_MONTH
        , SUM(OPEN) AS OPENS
        , NULL AS MoM_Pct_Chng
        , ROUND(((sum(OPEN) - LAG(sum(OPEN)) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)) ) / NULLIF(LAG(OPENS) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)), 0)*100),1) AS YoY_Pct_Chng

    FROM PROP_COV_CLMT P
    CROSS JOIN PROP_COMPARISON_DTS D
    WHERE
    (
        P.LST_DT::DATE >= DATE_TRUNC('MONTH', D.MAX_LST_DT)
        AND P.LST_DT::DATE <= D.MAX_LST_DT
    )
    OR
    (
        P.LST_DT::DATE >= DATE_TRUNC('MONTH', D.YOY_LST_DT)
        AND P.LST_DT::DATE <= D.YOY_LST_DT
    )

    GROUP BY ALL
)
, PROP_YTD_OPENS_CALC AS (
    SELECT
        YEAR(LST_DT) AS END_OF_MONTH
        , SUM(OPEN) AS OPENS
    FROM PROP_COV_CLMT 
    WHERE LST_DT >= DATE_TRUNC('year', CURRENT_DATE)
    GROUP BY ALL
)   


------------------------------------Paid severity and Open Origin for xNINJ -------------------------------------

,maxdate_cte_PO as (
    SELECT MAX(FIN_PRCS_CYCLE_DT) AS MAXDATE
    FROM   PPNCCWH.CWH_FINANCIALS.FC_FIN_INC_CLT_MO
    WHERE  FIN_PRCS_CYCLE_DT >= DATE_TRUNC('YEAR',ADD_MONTHS(CURRENT_DATE, -48)) AND FIN_PRCS_CYCLE_DT <= CURRENT_DATE
) 
, payment_alloc_PO as (
select 
	loss_exposure_sk,
	loss_disbursement_sk,
--	sum(alloc_usd_amt) as alloc_usd_amt, 
from 
	PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION 
where CUR_VER_IND = 'Y' and  alloc_rsn_dc = 'STANDARD INDEMNITY'
group by loss_exposure_sk, loss_disbursement_sk
)
,payment_disb_PO as (
select 
	LOSS_DISBURSEMENT_SK,
	TRANS_ORIG_CD
--	disb_usd_amt,
from PPNCCWH.CWH_CLAIMS.CV_LOSS_DISBURSEMENT
cross join maxdate_cte_PO m
where CUR_VER_IND = 'Y'  AND disb_stat_dc in ('TRANSFERRED','CLEARED','ISSUED')
and disb_iss_dt >= DATE_TRUNC('YEAR',ADD_MONTHS(m.MAXDATE, -48))
and disb_iss_dt <= m.MAXDATE
)
,payment_PO as (
select
	a.loss_exposure_sk,
--	sum(a.alloc_usd_amt) as alloc_usd_amt,
--	sum(d.disb_usd_amt) as disb_usd_amt,
	listagg( distinct d.TRANS_ORIG_CD,',') within group (order by d.TRANS_ORIG_CD) as TRANS_ORIG_CD
from payment_alloc_PO as a
inner join payment_disb_PO d
on a.loss_disbursement_sk = d.loss_disbursement_sk
group by a.loss_exposure_sk
)
,xpo_open_method_PO as (
 select loss_exposure_sk,
 CASE
       WHEN XPO.XPO_ACT_AGT_SYS_USER_IND IN ('Y','-') THEN 'SYSTEM'
       WHEN XPO.XPO_ACT_AGT_SYS_USER_IND = 'N' THEN 'MANUAL'
       ELSE NULL
       END AS EXPOSURE_OPEN_METHOD
       from ppnccwh.cwh_claims.cv_loss_exposure XPO 
       where XPO.XPO_ORIGL_OPEN_QTY = 1
)
,main_query_PO as (      
SELECT
      INC.FIN_PRCS_CYCLE_DT
    , lossver.PNC_LOSS_SK
    , expver.LOSS_EXPOSURE_SK
    , INC.STD_COV_CTGY_DC
    , CASE WHEN EXPVER.CLM_GRP_LEV_5_DC IS NOT NULL THEN EXPVER.CLM_GRP_LEV_5_DC 
        WHEN INC.STD_COV_CTGY_DC = 'COMP' AND INC.LOSS_CAU_DC = 'GLASS DAMAGE ONLY' THEN 'COMP GLASS'
        WHEN INC.STD_COV_CTGY_DC = 'COMP' AND INC.LOSS_CAU_DC <> 'GLASS DAMAGE ONLY' THEN 'COMP X GLASS'
        WHEN INC.STD_COV_CTGY_DC = 'RBI' THEN 'BI'
        ELSE INC.STD_COV_CTGY_DC END AS COVERAGE
    , INC.PNC_LINE_OF_BUS_DC AS LOB
    , LOSSVER.CAT_IND   
    , MAXDATE
    , SUM(INC.CLMT_INC_MO_ORIGL_OPEN_QTY) AS ORG_OPEN_QTY
    , SUM(INC.CLMT_INC_MO_FST_CWP_QTY) AS FCWP_QTY
    , SUM(INC.CLMT_INC_MO_INDM_NET_SALV_SBRO) AS NET_INDM
     
FROM      PPNCCWH.CWH_FINANCIALS.FC_FIN_INC_CLT_MO INC
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPVER ON INC.LOSS_EXPOSURE_VER_SK = EXPVER.LOSS_EXPOSURE_VER_SK 
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSSVER ON INC.LOSS_VER_SK = LOSSVER.LOSS_VER_SK 
LEFT JOIN (SELECT  MAX(FIN_PRCS_CYCLE_DT) AS MAXDATE
    FROM    PPNCCWH.CWH_FINANCIALS.FC_FIN_INC_CLT_MO
    WHERE   FIN_PRCS_CYCLE_DT <= CURRENT_DATE) MAXFINPRCSCYCLE
where 1=1
    and inc.pnc_line_of_bus_dc not in ('CBP', 'CLG') 
    AND INC.FIN_PRCS_CYCLE_DT
        BETWEEN TRUNC(ADD_MONTHS(MAXDATE, -48),'YEAR')
        AND MAXDATE
GROUP BY ALL
)

,Agg_P_PO AS (
select 
    main.*,
    p.trans_orig_cd,
--    p.alloc_usd_amt,
--    p.disb_usd_amt,
    x.exposure_open_method
from main_query_PO main
left join payment_PO p 
    on main.loss_exposure_sk = p.loss_exposure_sk
left join xpo_open_method_PO x
    on main.loss_exposure_sk = x.loss_exposure_sk
    where COVERAGE IN ('COLL','COMP X GLASS', 'PD', 'RR','UMPD' ) AND CAT_IND ='N'
   

)
,Calc_OrOp_Psvty AS (
Select 
     FIN_PRCS_CYCLE_DT
    ,SUM(ORG_OPEN_QTY) AS Origin_open
    ,SUM(NET_INDM)/SUM(FCWP_QTY) AS Paid_severity 
  FROM AGG_P_PO
    group by All
)

,mid_of_month_Calc_PO As (
    WITH CMonth_Calc_PdSvty_opOrg AS (
    SELECT LAST_DAY(INC.FIN_PRCS_CYCLE_DT) AS LST_DT
    , CASE WHEN INC.ACTR_COV_DC = 'DWG' THEN 'DWG'
      WHEN E.CLM_GRP_LEV_5_DC IN ('COLL','COMP X GLASS','PD','UMPD','RR') THEN 'MD'
      WHEN INC.PNC_LINE_OF_BUS_DC = 'AUT' AND INC.ACTR_COV_DC IN ('BI','RBI','UMBI') THEN 'BI/UMBI'
      ELSE 'OTHER' END AS EXPOTYPE
    , E.CLM_GRP_LEV_5_DC
    , SUM(INC.CLMT_INC_DAY_ORIGL_OPEN_QTY) AS OPEN_org
    , SUM(INC.CLMT_INC_DAY_FST_CWP_QTY) AS FCWP
    , SUM(INC.CLMT_INC_DAY_INDM_NET_SALV_SBRO) AS NET_INDM
    , SUM(INC.CLMT_INC_DAY_INDM_PD_AMT) AS GROSS_INDM
FROM PPNCCWH.CWH_FINANCIALS.FC_FIN_INC_CLT_DAY INC
LEFT JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE E ON INC.LOSS_EXPOSURE_SK = E.LOSS_EXPOSURE_SK AND E.CUR_VER_IND = 'Y'
LEFT JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS L ON INC.PNC_LOSS_SK = L.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'
WHERE INC.FIN_PRCS_CYCLE_DT BETWEEN DATE_TRUNC('YEAR',DATEADD(year,-1,CURRENT_DATE())) AND CURRENT_DATE
    AND INC.PNC_LINE_OF_BUS_DC IN ('HOM','AUT')
    AND (INC.ACTR_COV_DC IN ('DWG','RBI','BI') OR E.CLM_GRP_LEV_5_DC IN ('COLL','COMP X GLASS','PD','UMPD','RR','UMBI'))
    AND L.CAT_IND = 'N'
    AND EXPOTYPE = 'MD'
GROUP BY ALL
)
select 
    LST_DT
    ,SUM(NET_INDM) AS NET_INDM
    ,SUM(FCWP) AS FCWP
    ,sum(OPEN_org) as MM_Op_Org
    ,SUM(NET_INDM)/SUM(FCWP) AS MM_Paid_severity
    from CMonth_Calc_PdSvty_opOrg
    group by LST_DT

),
Combined_Metrics_OrgOp_PDSvty AS (
Select 
    M.LST_DT,
    F.FIN_PRCS_CYCLE_DT,
    M.NET_INDM,
    M.FCWP,
    F.Origin_open,
    F.Paid_severity,
    M.MM_Op_Org,
    M.MM_Paid_severity
    From mid_of_month_Calc_PO M
    LEFT JOIN Calc_OrOp_Psvty F ON M.LST_DT=F.FIN_PRCS_CYCLE_DT
    Group By ALL
)
--Select * from Combined_Metrics_OrgOp_PDSvty

,Main_logic_PaidSvty_opOrg AS (
   SELECT LST_DT
   ,MM_Op_Org
   ,MM_Paid_severity
   --,NET_INDM,FCWP
   ,Origin_open
   ,Paid_severity
   ,FIN_PRCS_CYCLE_DT
   
    ,LAG(Origin_open, 1, 0) OVER (ORDER BY FIN_PRCS_CYCLE_DT) AS previous_month_OrgOpen
    ,LAG(Origin_open, 12, 0) OVER (ORDER BY FIN_PRCS_CYCLE_DT) AS previous_year_month_OrgOpen
    ,LAG(Paid_severity, 1, 0) OVER (ORDER BY FIN_PRCS_CYCLE_DT) AS previous_month_PdSvty
    ,LAG(Paid_severity, 12, 0) OVER (ORDER BY FIN_PRCS_CYCLE_DT) AS previous_year_month_PdSvty
   ,CASE WHEN LST_DT > (CURRENT_DATE() - 2) then MM_Op_Org 
        WHEN LST_DT <= (CURRENT_DATE() - 2) then Origin_open
        ELSE Origin_open
        END AS Org_Open_Metric
    ,CASE WHEN LST_DT > (CURRENT_DATE() - 2) then MM_Paid_severity 
        WHEN LST_DT <= (CURRENT_DATE() - 2) then Paid_severity
        ELSE Paid_severity
        END AS Paid_severity_Metric
    ---- Calculate MoM Change - for previous month use dashboard value[x]
            -- MoM Change (%)
    ,( (Org_Open_Metric - previous_month_OrgOpen) / NULLIF(previous_month_OrgOpen, 0) ) * 100 AS MoM_Change_Pct_OgOp
    ,( (Paid_severity_Metric - previous_month_PdSvty) / NULLIF(previous_month_PdSvty, 0) ) * 100 AS MoM_Change_Pct_PdSvty
            --YoY Change (%)
    ,((Org_Open_Metric - previous_year_month_OrgOpen) / NULLIF(previous_year_month_OrgOpen, 0)) * 100 AS YoY_Change_Pct_OgOp
    ,((Paid_severity_Metric - previous_year_month_PdSvty) / NULLIF(previous_year_month_PdSvty, 0)) * 100 AS YoY_Change_Pct_PdSvty

    ----YTD Calculations
      -- Calculate the final YTD percentage
    ,CASE WHEN DATE_TRUNC('month',LST_DT) = DATE_TRUNC('month',CURRENT_DATE())
         THEN SUM(MM_Op_Org) OVER (PARTITION BY YEAR(LST_DT) ORDER BY LST_DT)
         ELSE SUM(Origin_open) OVER (PARTITION BY YEAR(FIN_PRCS_CYCLE_DT) ORDER BY FIN_PRCS_CYCLE_DT) 
         END AS ytd_OrgOpen

    ,CASE WHEN DATE_TRUNC('month',LST_DT) = DATE_TRUNC('month',CURRENT_DATE())
         THEN SUM(NET_INDM) OVER (PARTITION BY DATE_TRUNC('YEAR', LST_DT) ORDER BY LST_DT
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) / NULLIF(SUM(FCWP) OVER (PARTITION BY DATE_TRUNC('YEAR', LST_DT) ORDER BY LST_DT
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW),0)
         ELSE SUM(NET_INDM) OVER (PARTITION BY DATE_TRUNC('YEAR', FIN_PRCS_CYCLE_DT) ORDER BY FIN_PRCS_CYCLE_DT
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) / NULLIF(SUM(FCWP) OVER (PARTITION BY DATE_TRUNC('YEAR', FIN_PRCS_CYCLE_DT) ORDER BY FIN_PRCS_CYCLE_DT
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW),0)
         END AS ytd_PdSvty
         
    FROM Combined_Metrics_OrgOp_PDSvty
    Qualify ROW_NUMBER() OVER (ORDER BY LST_DT DESC ) =1
    )
--select * from Main_logic_PaidSvty_opOrg

-------------------------------------Pending XINJ MEtric ----------------------------
,TOTAL_INDEMNITY_atty AS (
    SELECT 
        ALLOC.LOSS_EXPOSURE_SK
        , SUM(ALLOC.ALLOC_NET_INDM_AMT) AS TOTAL_INDEMNITY
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPOSURE
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION ALLOC ON EXPOSURE.LOSS_EXPOSURE_VER_SK = ALLOC.LOSS_EXPOSURE_VER_SK
    WHERE acct_entry_actn_dc not in ('PEND','SUBMITTING','PENDING APPROVAL','AWAITING SUBMISSION', 'NOTIFYING') 
    GROUP BY 1
)
,ATTNY_NM_atty
AS (
SELECT LISTAGG(DISTINCT PTY.LOSS_PRTY_NM, ', ') AS ATTNY_NM
        ,PTY2.LOSS_PARTY_SK
    FROM PPNCCWH.CWH_CLAIMS.CU_LOSS_RELATIONSHIP REL
    INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY PTY ON PTY.LOSS_PARTY_SK = REL.RLTN_LOSS_PARTY_SK
        AND PTY.CUR_VER_IND = 'Y'
        AND PTY.DEL_REC_IND = 'N'
    LEFT JOIN (
       SELECT LOSS_PARTY_SK
           ,LOSS_PRTY_NM
       FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY
       WHERE 1=1
           AND CUR_VER_IND = 'Y'
           AND DEL_REC_IND = 'N'
           AND LOSS_PRTY_TYP_DC = 'PERSON'
       ) PTY2 ON PTY2.LOSS_PARTY_SK = REL.LOSS_PARTY_SK
    WHERE 1=1
    	AND PTY.DEL_REC_IND = 'N'
    	AND PTY.LOSS_PRTY_TYP_DC IN (
    		'LAW FIRM'
    		,'ATTORNEY'
    		)
    GROUP BY ALL
    )    
,PENDING_xinj AS (
SELECT *,
COUNT(distinct LOSS_EXPOSURE_SK) OVER (PARTITION BY AS_OF_DT, XPO_OWN_EMP_NR) ADJ_PENDING_CNT
FROM(  
SELECT 
EXP_PEND.AS_OF_DT,
LOSS.NI_MBR_NR || '-' || LOSS.LOSS_RPT_SEQ_NR AS MEMBER_NUMBER,
EXP.CLM_GRP_LEV_5_DC,
EXP.XPO_ORIGL_OPEN_DT,
EXP.XPO_REOP_DT,
EXP.XPO_LWST_EXST_IND,
EXP.XPO_SPF_RSV_AMT,
EXP.COV_AVAL_PER_PERS_LIMT_VAL_TXT,
EXP.COV_AVAL_PER_ACC_LIMT_VAL_TXT,
EXP.XPO_AUTO_DED_WAIV_IND,
EXP.XPO_SEG_NM AS EXPOSURE_SEGMENT,
LOSS.CAT_IND,
LOSS.CAT_CD,
LOSS.CLM_EVNT_ID_NR,
LOSS.CLM_EVNT_NM,
LOSS.FNOL_DT,
LOSS.LIAB_ASMT_STAT_DC,
LOSS.AFLT_CATGY_DC,
LOSS.SIU_ASGMT_IND,
IFF(LOSS.LOSS_CAU_SUBTYP_DC = '-', LOSS.LOSS_CAU_DC, LOSS.LOSS_CAU_DC || '-' || LOSS.LOSS_CAU_SUBTYP_DC) AS LOSS_CAUSE,
--LOSS.LOSS_LOC_DC,
CASE WHEN LOSS.LOSS_DOM_FGN_LOC_DC = 'FOREIGN' THEN 'FOREIGN'
     ELSE LOSS.LOSS_LOC_DC END AS LOSS_LOC_DC,
POLICY.BASE_LOC_DC,
SUBJECT.LTE_EST_RECV_MOI_CTG_DC,
SUBJECT.TOT_LOSS_ASGMT_IND,
SUBJECT.LTE_SCHD_INSP_MOI_CTG_DC,
IFF(SUBJECT.AUTO_CONF_TOT_LOSS_IND IS NULL OR SUBJECT.AUTO_CONF_TOT_LOSS_IND= '-','N',SUBJECT.AUTO_CONF_TOT_LOSS_IND) AS AUTO_CONF_TOT_LOSS_IND,
PARTY.ATTY_REP_IND,
PARTY.LOSS_PRTY_SEQ_NR,
POLICY.PNC_PROD_CTGY_NM,
COALESCE(AUTO_POLICY.ASM_PR_BI_ACC_LMT_TXT, M1_AUTO_POLICY.POL_BI_LIMIT_CD) AS POLICY_BI_ACC_LMT,
COALESCE(AUTO_POLICY.ASM_PR_BI_PER_LMT_TXT, M1_AUTO_POLICY.POL_BI_LIMIT_CD) AS POLICY_BI_PER_LMT,
EXP.XPO_OWN_UNIT_NR,
IFF(user_group.GRP_NM IS NULL, exp.XPO_OWN_UNIT_MST_NM, user_group.GRP_NM) AS EO_MST_GROUP_NAME,
IFF(USER_GROUP_LOSS.GRP_NM IS NULL, LOSS.PRI_CLM_HND_UNIT_MST_NM, USER_GROUP_LOSS.GRP_NM) AS PCH_MST_GROUP_NAME,
        
LOSS.REC_SYS_ORIG_CD AS SOURCE_SYSTEM,
LOSS.LOSS_DOM_FGN_LOC_DC,
CASE WHEN LOSS.CNTC_METH_DC IN ('SPEECH', 'MOBILE', 'NON-MEMBER SELF SERVICE', 'INTERNET', 'VISUAL-IVR', 'TABLET') THEN 'DIGTAL_FNOL' 
    ELSE 'NON-DIGITAL_FNOL' END AS FNOL_DGTL_IND,
EXP.LOSS_EXPOSURE_SK,
EXP.XPO_OWN_EMP_NR,
TOTAL_INDEMNITY.TOTAL_INDEMNITY,
EXP_PEND.XPO_PND_QTY AS EXP_PENDING_QTY,
'Daily' as Time_Indicator,
MIN(ALLOC.FACT_EFFECTIVE_TS) AS FIRST_PAYMENT_TS,
MAX(ALLOC.FACT_EFFECTIVE_TS) AS LATEST_PAYMENT_TS,
DATEDIFF(days,EXP.XPO_ORIGL_OPEN_DT,CURRENT_DATE()) AS DAYS_SINCE_OPEN_QTY,
DATEDIFF(days,LOSS.FNOL_DT,CURRENT_DATE()) AS DAYS_SINCE_LOSS_OPEN_QTY,
ATTNY_NM.ATTNY_NM //NOT VERSIONED DATA, ONLY MOST CURRENT VERSION
FROM "PPNCCWH"."CWH_CLAIMS"."FC_LOSS_EXPOSURE_PEND_DAY" EXP_PEND
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_EXPOSURE" EXP ON EXP_PEND.LOSS_EXPOSURE_VER_SK = EXP.LOSS_EXPOSURE_VER_SK AND EXP.xpo_del_rec_ind = 'N'
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS" LOSS ON EXP_PEND.LOSS_VER_SK = LOSS.LOSS_VER_SK 
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_POLICY" POLICY ON EXP_PEND.LOSS_POLICY_VER_SK = POLICY.LOSS_POLICY_VER_SK
LEFT JOIN "PPNCCWH"."CWH_POLICY"."CV_AUTO_POLICY" AUTO_POLICY ON POLICY.PNC_POLICY_VER_SK = AUTO_POLICY.PNC_POLICY_VER_SK
LEFT JOIN PPNCCWH.CWH_POLICY.VW_AUTO_INS_POL M1_AUTO_POLICY ON POLICY.PNC_POLICY_VER_SK = M1_AUTO_POLICY.INS_POL_VER_SK
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_DAMAGED_SUBJECT" SUBJECT ON EXP_PEND.LOSS_DAMAGED_SUBJECT_VER_SK = SUBJECT.LOSS_DAMAGED_SUBJECT_VER_SK
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_PARTY" PARTY ON PARTY.LOSS_PARTY_VER_SK = EXP_PEND.LOSS_PARTY_VER_SK 
LEFT JOIN ATTNY_NM_atty ATTNY_NM ON EXP.LOSS_PARTY_SK = ATTNY_NM.LOSS_PARTY_SK 
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_ALLOCATION" ALLOC ON EXP.LOSS_EXPOSURE_VER_SK = ALLOC.LOSS_EXPOSURE_VER_SK AND ALLOC.ALLOC_TYPE_DC = 'INDEMNITY'
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" WORKER_RPT ON RIGHT(UPPER(EXP.XPO_OWN_EMP_NR), 5) = WORKER_RPT.WORKER_PARTY_ID AND EXP_PEND.AS_OF_DT >= Date(WORKER_RPT.VALID_FROM_TS) and EXP_PEND.AS_OF_DT < Date(WORKER_RPT.VALID_TO_TS)
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" WORKER_RPT_CURRENT ON RIGHT(UPPER(EXP.XPO_OWN_EMP_NR), 5) = WORKER_RPT_CURRENT.WORKER_PARTY_ID AND WORKER_RPT_CURRENT.CURRENT_RECORD_IND = 'Y'
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" WORKER_RPT_LOSS ON RIGHT(UPPER(LOSS.PRI_CLM_HND_EMP_NR), 5) = WORKER_RPT_LOSS.WORKER_PARTY_ID AND EXP_PEND.AS_OF_DT >= Date(WORKER_RPT_LOSS.VALID_FROM_TS) and EXP_PEND.AS_OF_DT < Date(WORKER_RPT_LOSS.VALID_TO_TS)
LEFT JOIN TOTAL_INDEMNITY_atty TOTAL_INDEMNITY ON EXP.LOSS_EXPOSURE_SK = TOTAL_INDEMNITY.LOSS_EXPOSURE_SK
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_CLAIM_USER_GROUP" USER_GROUP ON EXP.XPO_OWNR_USR_GRP_SK = USER_GROUP.USR_GRP_SK and EXP.fact_effective_ts between user_group.fact_effective_ts and user_group.fact_effective_end_ts
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_CLAIM_USER_GROUP" USER_GROUP_LOSS ON LOSS.PRI_CLM_HND_USR_GRP_SK = USER_GROUP_LOSS.USR_GRP_SK and loss.fact_effective_ts between user_group_loss.fact_effective_ts and USER_GROUP_LOSS.fact_effective_end_ts
WHERE LOSS.PNC_LINE_OF_BUS_DC IN ('PERSONAL AUTO')
AND LOSS.LOSS_STATUS_DC NOT IN ('DELETE')
AND EXP_PEND.AS_OF_DT >= DATEADD(Month, -1, current_date()) 
GROUP BY ALL


) 
union
SELECT *,
COUNT(distinct LOSS_EXPOSURE_SK) OVER (PARTITION BY AS_OF_DT, XPO_OWN_EMP_NR) ADJ_PENDING_CNT
FROM(
SELECT 
EXP_PEND.AS_OF_DT,
LOSS.NI_MBR_NR || '-' || LOSS.LOSS_RPT_SEQ_NR AS MEMBER_NUMBER,
EXP.CLM_GRP_LEV_5_DC,
EXP.XPO_ORIGL_OPEN_DT,
EXP.XPO_REOP_DT,
EXP.XPO_LWST_EXST_IND,
EXP.XPO_SPF_RSV_AMT,
EXP.COV_AVAL_PER_PERS_LIMT_VAL_TXT,
EXP.COV_AVAL_PER_ACC_LIMT_VAL_TXT,
EXP.XPO_AUTO_DED_WAIV_IND,
EXP.XPO_SEG_NM AS EXPOSURE_SEGMENT,
LOSS.CAT_IND,
LOSS.CAT_CD,
LOSS.CLM_EVNT_ID_NR,
LOSS.CLM_EVNT_NM,
LOSS.FNOL_DT,
LOSS.LIAB_ASMT_STAT_DC,
LOSS.AFLT_CATGY_DC,
LOSS.SIU_ASGMT_IND,
IFF(LOSS.LOSS_CAU_SUBTYP_DC = '-', LOSS.LOSS_CAU_DC, LOSS.LOSS_CAU_DC || '-' || LOSS.LOSS_CAU_SUBTYP_DC) AS LOSS_CAUSE,
--LOSS.LOSS_LOC_DC,
CASE WHEN LOSS.LOSS_DOM_FGN_LOC_DC = 'FOREIGN' THEN 'FOREIGN'
     ELSE LOSS.LOSS_LOC_DC END AS LOSS_LOC_DC,
POLICY.BASE_LOC_DC,
SUBJECT.LTE_EST_RECV_MOI_CTG_DC,
SUBJECT.TOT_LOSS_ASGMT_IND,
SUBJECT.LTE_SCHD_INSP_MOI_CTG_DC,
IFF(SUBJECT.AUTO_CONF_TOT_LOSS_IND IS NULL OR SUBJECT.AUTO_CONF_TOT_LOSS_IND= '-','N',SUBJECT.AUTO_CONF_TOT_LOSS_IND) AS AUTO_CONF_TOT_LOSS_IND,
PARTY.ATTY_REP_IND,
PARTY.LOSS_PRTY_SEQ_NR,
POLICY.PNC_PROD_CTGY_NM,
COALESCE(AUTO_POLICY.ASM_PR_BI_ACC_LMT_TXT, M1_AUTO_POLICY.POL_BI_LIMIT_CD) AS POLICY_BI_ACC_LMT,
COALESCE(AUTO_POLICY.ASM_PR_BI_PER_LMT_TXT, M1_AUTO_POLICY.POL_BI_LIMIT_CD) AS POLICY_BI_PER_LMT,
EXP.XPO_OWN_UNIT_NR,
IFF(user_group.GRP_NM IS NULL, exp.XPO_OWN_UNIT_MST_NM, user_group.GRP_NM) AS EO_MST_GROUP_NAME,
IFF(USER_GROUP_LOSS.GRP_NM IS NULL, LOSS.PRI_CLM_HND_UNIT_MST_NM, USER_GROUP_LOSS.GRP_NM) AS PCH_MST_GROUP_NAME,
            
LOSS.REC_SYS_ORIG_CD AS SOURCE_SYSTEM,
LOSS.LOSS_DOM_FGN_LOC_DC,
CASE WHEN LOSS.CNTC_METH_DC IN ('SPEECH', 'MOBILE', 'NON-MEMBER SELF SERVICE', 'INTERNET', 'VISUAL-IVR', 'TABLET') THEN 'DIGTAL_FNOL' 
    ELSE 'NON-DIGITAL_FNOL' END AS FNOL_DGTL_IND,
EXP.LOSS_EXPOSURE_SK,
EXP.XPO_OWN_EMP_NR,
TOTAL_INDEMNITY.TOTAL_INDEMNITY,
EXP_PEND.XPO_PND_QTY AS EXP_PENDING_QTY,
'Weekly' as Time_Indicator,
MIN(ALLOC.FACT_EFFECTIVE_TS) AS FIRST_PAYMENT_TS,
MAX(ALLOC.FACT_EFFECTIVE_TS) AS LATEST_PAYMENT_TS,
DATEDIFF(days,EXP.XPO_ORIGL_OPEN_DT,CURRENT_DATE()) AS DAYS_SINCE_OPEN_QTY,
DATEDIFF(days,LOSS.FNOL_DT,CURRENT_DATE()) AS DAYS_SINCE_LOSS_OPEN_QTY,
ATTNY_NM.ATTNY_NM //NOT VERSIONED DATA, ONLY MOST CURRENT VERSION
 
FROM "PPNCCWH"."CWH_CLAIMS"."FC_LOSS_EXPOSURE_PEND_DAY" EXP_PEND
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_EXPOSURE" EXP ON EXP_PEND.LOSS_EXPOSURE_VER_SK = EXP.LOSS_EXPOSURE_VER_SK AND EXP.xpo_del_rec_ind = 'N'
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS" LOSS ON EXP_PEND.LOSS_VER_SK = LOSS.LOSS_VER_SK 
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_POLICY" POLICY ON EXP_PEND.LOSS_POLICY_VER_SK = POLICY.LOSS_POLICY_VER_SK
LEFT JOIN "PPNCCWH"."CWH_POLICY"."CV_AUTO_POLICY" AUTO_POLICY ON POLICY.PNC_POLICY_VER_SK = AUTO_POLICY.PNC_POLICY_VER_SK
LEFT JOIN PPNCCWH.CWH_POLICY.VW_AUTO_INS_POL M1_AUTO_POLICY ON POLICY.PNC_POLICY_VER_SK = M1_AUTO_POLICY.INS_POL_VER_SK
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_DAMAGED_SUBJECT" SUBJECT ON EXP_PEND.LOSS_DAMAGED_SUBJECT_VER_SK = SUBJECT.LOSS_DAMAGED_SUBJECT_VER_SK
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_PARTY" PARTY ON PARTY.LOSS_PARTY_VER_SK = EXP_PEND.LOSS_PARTY_VER_SK 
LEFT JOIN ATTNY_NM_atty ATTNY_NM ON EXP.LOSS_PARTY_SK = ATTNY_NM.LOSS_PARTY_SK 
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_ALLOCATION" ALLOC ON EXP.LOSS_EXPOSURE_VER_SK = ALLOC.LOSS_EXPOSURE_VER_SK AND ALLOC.ALLOC_TYPE_DC = 'INDEMNITY'
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" WORKER_RPT ON RIGHT(UPPER(EXP.XPO_OWN_EMP_NR), 5) = WORKER_RPT.WORKER_PARTY_ID AND EXP_PEND.AS_OF_DT >= Date(WORKER_RPT.VALID_FROM_TS) and EXP_PEND.AS_OF_DT < Date(WORKER_RPT.VALID_TO_TS)
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" WORKER_RPT_CURRENT ON RIGHT(UPPER(EXP.XPO_OWN_EMP_NR), 5) = WORKER_RPT_CURRENT.WORKER_PARTY_ID AND WORKER_RPT_CURRENT.CURRENT_RECORD_IND = 'Y'
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" WORKER_RPT_LOSS ON RIGHT(UPPER(LOSS.PRI_CLM_HND_EMP_NR), 5) = WORKER_RPT_LOSS.WORKER_PARTY_ID AND EXP_PEND.AS_OF_DT >= Date(WORKER_RPT_LOSS.VALID_FROM_TS) and EXP_PEND.AS_OF_DT < Date(WORKER_RPT_LOSS.VALID_TO_TS)
LEFT JOIN TOTAL_INDEMNITY_atty TOTAL_INDEMNITY ON EXP.LOSS_EXPOSURE_SK = TOTAL_INDEMNITY.LOSS_EXPOSURE_SK
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_CLAIM_USER_GROUP" USER_GROUP ON EXP.XPO_OWNR_USR_GRP_SK = USER_GROUP.USR_GRP_SK and EXP.fact_effective_ts between user_group.fact_effective_ts and user_group.fact_effective_end_ts
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_CLAIM_USER_GROUP" USER_GROUP_LOSS ON LOSS.PRI_CLM_HND_USR_GRP_SK = USER_GROUP_LOSS.USR_GRP_SK and loss.fact_effective_ts between user_group_loss.fact_effective_ts and USER_GROUP_LOSS.fact_effective_end_ts
WHERE LOSS.PNC_LINE_OF_BUS_DC IN ('PERSONAL AUTO')
AND LOSS.LOSS_STATUS_DC NOT IN ('DELETE')
AND WEEK_END_IND = 'Y'
AND EXP_PEND.AS_OF_DT >= DATEADD(Month, -6, current_date())
  
GROUP BY ALL
)
union
SELECT *,
COUNT(distinct LOSS_EXPOSURE_SK) OVER (PARTITION BY AS_OF_DT, XPO_OWN_EMP_NR) ADJ_PENDING_CNT
FROM(
SELECT 
EXP_PEND.AS_OF_DT,
LOSS.NI_MBR_NR || '-' || LOSS.LOSS_RPT_SEQ_NR AS MEMBER_NUMBER,
EXP.CLM_GRP_LEV_5_DC,
EXP.XPO_ORIGL_OPEN_DT,
EXP.XPO_REOP_DT,
EXP.XPO_LWST_EXST_IND,
EXP.XPO_SPF_RSV_AMT,
EXP.COV_AVAL_PER_PERS_LIMT_VAL_TXT,
EXP.COV_AVAL_PER_ACC_LIMT_VAL_TXT,
EXP.XPO_AUTO_DED_WAIV_IND,
EXP.XPO_SEG_NM AS EXPOSURE_SEGMENT,
LOSS.CAT_IND,
LOSS.CAT_CD,
LOSS.CLM_EVNT_ID_NR,
LOSS.CLM_EVNT_NM,
LOSS.FNOL_DT,
LOSS.LIAB_ASMT_STAT_DC,
LOSS.AFLT_CATGY_DC,
LOSS.SIU_ASGMT_IND,
IFF(LOSS.LOSS_CAU_SUBTYP_DC = '-', LOSS.LOSS_CAU_DC, LOSS.LOSS_CAU_DC || '-' || LOSS.LOSS_CAU_SUBTYP_DC) AS LOSS_CAUSE,
--LOSS.LOSS_LOC_DC,
CASE WHEN LOSS.LOSS_DOM_FGN_LOC_DC = 'FOREIGN' THEN 'FOREIGN'
     ELSE LOSS.LOSS_LOC_DC END AS LOSS_LOC_DC,
POLICY.BASE_LOC_DC,
SUBJECT.LTE_EST_RECV_MOI_CTG_DC,
SUBJECT.TOT_LOSS_ASGMT_IND,
SUBJECT.LTE_SCHD_INSP_MOI_CTG_DC,
IFF(SUBJECT.AUTO_CONF_TOT_LOSS_IND IS NULL OR SUBJECT.AUTO_CONF_TOT_LOSS_IND= '-','N',SUBJECT.AUTO_CONF_TOT_LOSS_IND) AS AUTO_CONF_TOT_LOSS_IND,
PARTY.ATTY_REP_IND,
PARTY.LOSS_PRTY_SEQ_NR,
POLICY.PNC_PROD_CTGY_NM,
COALESCE(AUTO_POLICY.ASM_PR_BI_ACC_LMT_TXT, M1_AUTO_POLICY.POL_BI_LIMIT_CD) AS POLICY_BI_ACC_LMT,
COALESCE(AUTO_POLICY.ASM_PR_BI_PER_LMT_TXT, M1_AUTO_POLICY.POL_BI_LIMIT_CD) AS POLICY_BI_PER_LMT,
EXP.XPO_OWN_UNIT_NR,
IFF(user_group.GRP_NM IS NULL, exp.XPO_OWN_UNIT_MST_NM, user_group.GRP_NM) AS EO_MST_GROUP_NAME,
IFF(USER_GROUP_LOSS.GRP_NM IS NULL, LOSS.PRI_CLM_HND_UNIT_MST_NM, USER_GROUP_LOSS.GRP_NM) AS PCH_MST_GROUP_NAME,
       
LOSS.REC_SYS_ORIG_CD AS SOURCE_SYSTEM,
LOSS.LOSS_DOM_FGN_LOC_DC,
CASE WHEN LOSS.CNTC_METH_DC IN ('SPEECH', 'MOBILE', 'NON-MEMBER SELF SERVICE', 'INTERNET', 'VISUAL-IVR', 'TABLET') THEN 'DIGTAL_FNOL' 
    ELSE 'NON-DIGITAL_FNOL' END AS FNOL_DGTL_IND,
EXP.LOSS_EXPOSURE_SK,
EXP.XPO_OWN_EMP_NR,
TOTAL_INDEMNITY.TOTAL_INDEMNITY,
EXP_PEND.XPO_PND_QTY AS EXP_PENDING_QTY,
'Monthly' as Time_Indicator,

MIN(ALLOC.FACT_EFFECTIVE_TS) AS FIRST_PAYMENT_TS,
MAX(ALLOC.FACT_EFFECTIVE_TS) AS LATEST_PAYMENT_TS,
DATEDIFF(days,EXP.XPO_ORIGL_OPEN_DT,CURRENT_DATE()) AS DAYS_SINCE_OPEN_QTY,
DATEDIFF(days,LOSS.FNOL_DT,CURRENT_DATE()) AS DAYS_SINCE_LOSS_OPEN_QTY,
ATTNY_NM.ATTNY_NM //NOT VERSIONED DATA, ONLY MOST CURRENT VERSION

FROM "PPNCCWH"."CWH_CLAIMS"."FC_LOSS_EXPOSURE_PEND_DAY" EXP_PEND
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_EXPOSURE" EXP ON EXP_PEND.LOSS_EXPOSURE_VER_SK = EXP.LOSS_EXPOSURE_VER_SK AND EXP.xpo_del_rec_ind = 'N'
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS" LOSS ON EXP_PEND.LOSS_VER_SK = LOSS.LOSS_VER_SK 
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_POLICY" POLICY ON EXP_PEND.LOSS_POLICY_VER_SK = POLICY.LOSS_POLICY_VER_SK
LEFT JOIN "PPNCCWH"."CWH_POLICY"."CV_AUTO_POLICY" AUTO_POLICY ON POLICY.PNC_POLICY_VER_SK = AUTO_POLICY.PNC_POLICY_VER_SK
LEFT JOIN PPNCCWH.CWH_POLICY.VW_AUTO_INS_POL M1_AUTO_POLICY ON POLICY.PNC_POLICY_VER_SK = M1_AUTO_POLICY.INS_POL_VER_SK
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_DAMAGED_SUBJECT" SUBJECT ON EXP_PEND.LOSS_DAMAGED_SUBJECT_VER_SK = SUBJECT.LOSS_DAMAGED_SUBJECT_VER_SK
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_PARTY" PARTY ON PARTY.LOSS_PARTY_VER_SK = EXP_PEND.LOSS_PARTY_VER_SK 
LEFT JOIN ATTNY_NM_atty ATTNY_NM ON EXP.LOSS_PARTY_SK = ATTNY_NM.LOSS_PARTY_SK 
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_ALLOCATION" ALLOC ON EXP.LOSS_EXPOSURE_VER_SK = ALLOC.LOSS_EXPOSURE_VER_SK AND ALLOC.ALLOC_TYPE_DC = 'INDEMNITY'
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" WORKER_RPT ON RIGHT(UPPER(EXP.XPO_OWN_EMP_NR), 5) = WORKER_RPT.WORKER_PARTY_ID AND EXP_PEND.AS_OF_DT >= Date(WORKER_RPT.VALID_FROM_TS) and EXP_PEND.AS_OF_DT < Date(WORKER_RPT.VALID_TO_TS)
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" WORKER_RPT_CURRENT ON RIGHT(UPPER(EXP.XPO_OWN_EMP_NR), 5) = WORKER_RPT_CURRENT.WORKER_PARTY_ID AND WORKER_RPT_CURRENT.CURRENT_RECORD_IND = 'Y'
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" WORKER_RPT_LOSS ON RIGHT(UPPER(LOSS.PRI_CLM_HND_EMP_NR), 5) = WORKER_RPT_LOSS.WORKER_PARTY_ID AND EXP_PEND.AS_OF_DT >= Date(WORKER_RPT_LOSS.VALID_FROM_TS) and EXP_PEND.AS_OF_DT < Date(WORKER_RPT_LOSS.VALID_TO_TS)
LEFT JOIN TOTAL_INDEMNITY_atty TOTAL_INDEMNITY ON EXP.LOSS_EXPOSURE_SK = TOTAL_INDEMNITY.LOSS_EXPOSURE_SK
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_CLAIM_USER_GROUP" USER_GROUP ON EXP.XPO_OWNR_USR_GRP_SK = USER_GROUP.USR_GRP_SK and EXP.fact_effective_ts between user_group.fact_effective_ts and user_group.fact_effective_end_ts
LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_CLAIM_USER_GROUP" USER_GROUP_LOSS ON LOSS.PRI_CLM_HND_USR_GRP_SK = USER_GROUP_LOSS.USR_GRP_SK and loss.fact_effective_ts between user_group_loss.fact_effective_ts and USER_GROUP_LOSS.fact_effective_end_ts
WHERE LOSS.PNC_LINE_OF_BUS_DC IN ('PERSONAL AUTO')
AND LOSS.LOSS_STATUS_DC NOT IN ('DELETE')
AND MONTH_END_IND= 'Y'
AND EXP_PEND.AS_OF_DT >= DATEADD(Month, -13, current_date())
GROUP BY ALL


))
,calc_pend as (
SELECT PENDING.*,
 -- Step 1: Add salt
    MEMBER_NUMBER || 'bn1KsE&*jk5m(lCmUEDU' AS salted_value,
    -- Step 2: Base64 encode
    BASE64_ENCODE(
        (
            MEMBER_NUMBER || 'bn1KsE&*jk5m(lCmUEDU'
        )
    ) AS launch_param,
    -- Step 3: Final Guidewire URL
    'https://cc-prod-pcprod.usaa.gamma-2.us-east-1.guidewire.net/ClaimSummaryLink.do?launch=' ||
    BASE64_ENCODE(
        (
            MEMBER_NUMBER || 'bn1KsE&*jk5m(lCmUEDU'
        )
    ) ||
    '&gw-tab=new' AS gw_url,
IFF(ADJ_PENDING_CNT>50,'Y','N') AS PENDING_GRE_THAN_50_IND,---THIS IS TO GET EMP NR WITH A PENDING >50 TO WEED OUT EMPLOYEES NOT HANDLING CLAIMS(FMLA,LEAVE,OOO,ETFC)
CASE WHEN DAYS_SINCE_OPEN_QTY BETWEEN 1 AND 3 THEN '1-3 Days'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 4 AND 6 THEN '4-6 Days'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 7 AND 9 THEN '7-9 Days' 
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 10 AND 12 THEN '10-12 Days'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 13 AND 21 THEN '13-21 Days'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 22 AND 30 THEN '22-30 Days'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 31 AND 45 THEN '31-45 Days'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 46 AND 60 THEN '46-60 Days'
            WHEN DAYS_SINCE_OPEN_QTY >= 60 THEN '>60 Days' 
        END AS RNG_DAYS_SINCE_ORG_OPEN_SHORT_TERM,
CASE WHEN DAYS_SINCE_OPEN_QTY BETWEEN 0 AND 91 THEN '0-3 Months'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 92 AND 182 THEN '3-6 Months'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 183 AND 365 THEN '6-12 Months'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 366 AND 730 THEN '1-2 Years'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 731 AND 1095 THEN '2-3 Years'
            WHEN DAYS_SINCE_OPEN_QTY BETWEEN 1096 AND 1460 THEN '3-4 Years'
            WHEN DAYS_SINCE_OPEN_QTY >= 1461 THEN '>4 Years'
        ELSE 'Do Not Include' END AS RNG_DAYS_SINCE_ORG_OPEN_LONG_TERM,
DATEDIFF(days,LATEST_PAYMENT_TS,CURRENT_DATE()) AS DAYS_SINCE_LAST_PAYMENT
FROM PENDING_xinj PENDING
)
--select distinct as_of_dt from calc_pend 

-- 1. Daily CTE: Captures your latest active day (e.g., 2026-10-12)

,latest_daily_record_pend AS (
    SELECT
        AS_OF_DT::DATE AS AS_OF_DT,
        SUM(EXP_PENDING_QTY) AS current_daily_value
    FROM Calc_Pend
    WHERE TIME_INDICATOR = 'Daily'
      AND CLM_GRP_LEV_5_DC IN ('COLL','COMP X GLASS','PD','UMPD','RR')
      AND CAT_IND = 'N'
      AND LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
      AND AS_OF_DT = (SELECT MAX(AS_OF_DT) FROM Calc_Pend WHERE TIME_INDICATOR = 'Daily')
    GROUP BY AS_OF_DT::DATE
)

--select * from latest_daily_record_pend

-- 2. Monthly Summarized CTE: Pulls historical records using 'Monthly' indicator
,monthly_summarized_data_pend AS (
    SELECT
        AS_OF_DT::DATE AS AS_OF_DT,
        SUM(EXP_PENDING_QTY) AS monthly_metric_value
    FROM Calc_Pend
    WHERE TIME_INDICATOR = 'Monthly'           --  Safe long-term historical source
      AND CLM_GRP_LEV_5_DC IN ('COLL','COMP X GLASS','PD','UMPD','RR')
      AND CAT_IND = 'N'
      AND LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
      AND AS_OF_DT >= DATEADD('month', -36, CURRENT_DATE())
    GROUP BY AS_OF_DT::DATE
),
-- 3. Monthly YTD CTE: Sum of Month-End values only (current calendar year)
ytd_month_ends_pend AS (
    SELECT
        SUM(monthly_metric_value) AS ytd_value
    FROM monthly_summarized_data_pend
    WHERE AS_OF_DT BETWEEN DATE_TRUNC('year', (SELECT MAX(AS_OF_DT) FROM latest_daily_record_pend))
                      AND (SELECT MAX(AS_OF_DT) FROM latest_daily_record_pend)
)
-- 4. Final Select: Combine Daily current records with long-term Monthly metrics
,Final_pend as (
SELECT
    d.AS_OF_DT AS CURRENT_DATE,
    d.current_daily_value AS CURRENT_VALUE,
    y.ytd_value AS YTD_VALUE_MONTH_ENDS,
    -- Previous Month-End Info
    pm.AS_OF_DT AS PREV_MONTH_LAST_DATE,
    pm.monthly_metric_value AS PREV_MONTH_LAST_VALUE,
    -- Previous Year Same Month-End Info
    py.AS_OF_DT AS PREV_YEAR_LAST_DATE,
    py.monthly_metric_value AS PREV_YEAR_LAST_VALUE,
    -- MoM and YoY Differences (Daily current - Monthly historical)
    (d.current_daily_value - pm.monthly_metric_value) AS MoM_Diff,
    (d.current_daily_value - py.monthly_metric_value) AS YoY_Diff,
    -- Percentage Variations
    ROUND((d.current_daily_value - pm.monthly_metric_value) / NULLIF(pm.monthly_metric_value, 0) * 100, 2) AS MoM_Pct,
    ROUND((d.current_daily_value - py.monthly_metric_value) / NULLIF(py.monthly_metric_value, 0) * 100, 2) AS YoY_Pct
FROM latest_daily_record_pend d
CROSS JOIN ytd_month_ends_pend y
LEFT JOIN monthly_summarized_data_pend pm
    ON pm.AS_OF_DT = LAST_DAY(DATEADD('month', -1, d.AS_OF_DT))
LEFT JOIN monthly_summarized_data_pend py
    ON py.AS_OF_DT = LAST_DAY(DATEADD('year', -1, d.AS_OF_DT))

)
,final_pending_Calc_xninj as (
SELECT
CURRENT_DATE as AS_OF_DT,
CURRENT_VALUE as Pending_Metric,
-----MoMChange------------
MoM_Pct as MoM_Change_xinj_Pend,
----YoYChange-------------
YoY_Pct as YoY_Change_xinj_Pend,
YTD_VALUE_MONTH_ENDS as YTD_Pending
from Final_pend
QUALIFY ROW_NUMBER() OVER (ORDER BY AS_OF_DT DESC) =1
--order by AS_OF_DT DESC
)
--select * from final_pending_Calc_xninj

--------------------------------Close ratio xinj - Property-------------------------------------------

,CLOSE_RATIO_CR AS (
    SELECT
    E.FACT_EFFECTIVE_DT AS ACTIONDATE
    , D.WEEK_END_DT AS END_OF_WEEK_DT
    , D.END_OF_MONTH_DT AS END_OF_MONTH
    , L.CAT_IND
    , L.PNC_LINE_OF_BUS_DC
    , L.LOSS_CAU_DC
    , E.CLM_GRP_LEV_5_DC
    , L.LOSS_LOC_CD
    , L.LOSS_DOM_FGN_LOC_DC
    , P.PNC_PROD_CTGY_NM
    , CASE WHEN L.PNC_LINE_OF_BUS_CD IN ('FLD', 'WIN') THEN 'YES' ELSE 'NO' END AS FLOOD_WIND_LOB_IND
    , CASE WHEN L.PNC_LINE_OF_BUS_DC IN ('HOMEOWNERS') THEN 'PROP'
            WHEN E.CLM_GRP_LEV_5_DC IN ('COLL','COMP X GLASS','PD','UMPD','RR') AND L.PNC_LINE_OF_BUS_CD NOT IN ('FLD', 'WIN') AND L.PNC_LINE_OF_BUS_DC IN ('PERSONAL AUTO') THEN 'xINJ'
            END AS LOB
    
   -- , CASE WHEN YEAR(E.XPO_ORIGL_OPEN_DT) = 1800 AND E.INIT_VER_IND = 'Y' THEN 1 ELSE E.XPO_ORIGL_OPEN_QTY END AS ORIG_OPEN_QTY
   
    , CASE WHEN YEAR(E.XPO_ORIGL_OPEN_DT) = 1800 AND E.INIT_VER_IND = 'Y' 
    THEN 1 
    ELSE (CAST(CASE WHEN L.LOSS_SYS_ORIG_CD = 'CLAIMS-PERS-GWCC' 
    AND  L.CNTC_METH_DC IN ('MOBILE','INTERNET')  
    AND  L.PNC_LINE_OF_BUS_CD IN ('REN','HOM','VPP') 
    AND  E.CLM_GRP_LEV_5_DC IN ('UPP','VPP') 
    AND YEAR(E.XPO_ORIGL_OPEN_DT) = 1800 
    AND E.INIT_VER_IND = 'Y' and E.FACT_EFFECTIVE_TS >= '2026-01-01' THEN 1 
    ELSE E.XPO_ORIGL_OPEN_QTY END AS DECIMAL(38,0)))  
    END AS ORIG_OPEN_QTY
    
    , E.SOURCE_SYSTEM 
    , SUM(E.XPO_ORIGL_CLS_QTY) AS ORIGINALCLOSES 
    , SUM(ORIG_OPEN_QTY) AS ORIGINALOPENS
    --, SUM(E.XPO_DEL_QTY) AS DELETES
    , SUM((CAST(E.xpo_del_qty AS DECIMAL(38,0))) - (CAST(CASE WHEN L.LOSS_SYS_ORIG_CD = 'CLAIMS-PERS-GWCC' AND E.XPO_DEL_QTY > 0 AND                
        E.XPO_ORIGL_CLS_DT > '1800-01-01' and E.FACT_EFFECTIVE_TS >= '2026-01-01' THEN E.XPO_DEL_QTY ELSE 0 END AS DECIMAL(38,0))) ) AS DELETES
        
    , SUM(E.XPO_REOP_QTY) AS REOPENS
    , SUM(E.XPO_RECL_QTY) AS RECLOSES
    //not listed in Tableau dashboard
    , SUM(CASE WHEN E.XPO_DEL_QTY > 0 AND E.XPO_ORIGL_CLS_DT > '1800-01-01' THEN E.XPO_DEL_QTY ELSE 0 END) DELETESWITHCLOSES
    , SUM(CASE WHEN E.XPO_DEL_QTY > 0 AND XPO_ORIGL_OPEN_DT = '1800-01-01' THEN E.XPO_DEL_QTY ELSE 0 END) OTHEROPENS
    
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
INNER JOIN PPNCCWH.CWH_SHARED.DM_DATE D ON E.FACT_EFFECTIVE_DT = D.CALENDAR_DT
INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS L ON E.PNC_LOSS_SK = L.PNC_LOSS_SK 
AND L.CUR_VER_IND = 'Y'
left join ppnccwh.cwh_claims.cv_loss_policy p on L.loss_policy_ver_sk = p.loss_policy_ver_sk
WHERE E.FACT_EFFECTIVE_DT >= DATE(YEAR(CURRENT_DATE)-2 || '-01-01')
AND L.PNC_LINE_OF_BUS_DC not in ('-')
AND L.CAT_IND = 'N'
GROUP BY ALL
)
,Monthly_Base_CR AS (
    -- Step 1: Get the clean aggregated totals for each month/LOB first
    -- (This replaces your base close_ratio query logic)
    SELECT
        END_OF_MONTH,
        LOB,
        SUM(ORIGINALCLOSES + RECLOSES + DELETES) AS monthly_num,
        SUM(ORIGINALOPENS + REOPENS) AS monthly_den
    FROM close_ratio_CR
    GROUP BY
        END_OF_MONTH,
        LOB
),
Time_Lag_Calculations_CR AS (
    -- Step 2: Use LAG to grab previous month/year components and SUM for YTD
    SELECT
        END_OF_MONTH,
        LOB,
        monthly_num,
        monthly_den,
        -- --- MoM LAGs (1 Month Ago) ---
        LAG(monthly_num, 1) OVER (PARTITION BY LOB ORDER BY END_OF_MONTH) AS prev_month_num,
        LAG(monthly_den, 1) OVER (PARTITION BY LOB ORDER BY END_OF_MONTH) AS prev_month_den,
        -- --- YoY LAGs (12 Months Ago) ---
        LAG(monthly_num, 12) OVER (PARTITION BY LOB ORDER BY END_OF_MONTH) AS prev_year_num,
        LAG(monthly_den, 12) OVER (PARTITION BY LOB ORDER BY END_OF_MONTH) AS prev_year_den,
        
        -- --- YTD Running Totals (Cumulative Sum resetting every Year) ---
        SUM(monthly_num) OVER (
            PARTITION BY LOB, DATE_TRUNC('YEAR', END_OF_MONTH)
            ORDER BY END_OF_MONTH
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS ytd_num,
        SUM(monthly_den) OVER (
            PARTITION BY LOB, DATE_TRUNC('YEAR', END_OF_MONTH)
            ORDER BY END_OF_MONTH
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS ytd_den
    FROM
        Monthly_Base_CR
)
-- Step 3: Compute the Final weighted ratios and changes
,final_closeRatio_xinj as (
SELECT
    END_OF_MONTH,
    LOB,
    -- Current Month's Ratio (%)
    ROUND(DIV0(monthly_num, monthly_den) * 100, 3) AS Close_Ratio,
    -- MoM Percentage Point Change (Current Month % - Previous Month %)
    ROUND((DIV0(monthly_num, monthly_den) - DIV0(prev_month_num, prev_month_den)) * 100,1) AS MoM_Change,
    
    -- YoY Percentage Point Change (Current Month % - Same Month Last Year %)
    ROUND( (DIV0(monthly_num, monthly_den) - DIV0(prev_year_num, prev_year_den)) * 100,1) AS YoY_Change,
    
    -- True Weighted YTD Close Ratio (%)
    ROUND(DIV0(ytd_num, ytd_den) * 100, 1) AS YTD_Close_Ratio
FROM
    Time_Lag_Calculations_CR
    Qualify ROW_NUMBER() OVER (PARTITION BY LOB ORDER BY END_OF_MONTH DESC ) =1
    )
--ORDER BY LOB, END_OF_MONTH DESC

--------------------------------------------property CR Calc -------------------------------    
, PROP_MOM_CR_CALC AS (
    SELECT
        END_OF_MONTH
        , ROUND((SUM(ORIGINALCLOSES+RECLOSES+DELETES) / SUM(ORIGINALOPENS+REOPENS)),3)*100 AS Close_Ratio
        , ROUND(((Close_Ratio - LAG(Close_Ratio) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)) ) / NULLIF(LAG(Close_Ratio) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)), 0))*100,1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng

    FROM CLOSE_RATIO_CR
    WHERE END_OF_MONTH >=  DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -1))
        AND END_OF_MONTH < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
        AND LOB = 'PROP'
    GROUP BY ALL

)

, PROP_YOY_CR_CALC AS (
    SELECT
        END_OF_MONTH
        , ROUND((SUM(ORIGINALCLOSES+RECLOSES+DELETES) / SUM(ORIGINALOPENS+REOPENS)),3)*100 AS Close_Ratio
        , NULL AS MoM_Pct_Chng
        , ROUND(((Close_Ratio - LAG(Close_Ratio) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)) ) / NULLIF(LAG(Close_Ratio) OVER (ORDER BY DATE_TRUNC('month', END_OF_MONTH)), 0))*100,1) AS YoY_Pct_Chng

    FROM CLOSE_RATIO_CR
    WHERE DATE_TRUNC('month', END_OF_MONTH) IN (
        DATE_TRUNC('month', CURRENT_DATE),
        DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -12))
        )
        AND LOB = 'PROP'
    GROUP BY ALL
)

, PROP_YTD_CR_CALC AS (
    SELECT
        ROUND((SUM(ORIGINALCLOSES+RECLOSES+DELETES) / SUM(ORIGINALOPENS+REOPENS)),3) AS Close_Ratio
    FROM CLOSE_RATIO_CR
    WHERE YEAR(END_OF_MONTH) = YEAR(CURRENT_DATE)
        AND LOB = 'PROP'
    GROUP BY ALL
)







, PROP_CYCLE_TIME AS (
    WITH OPEN_DT AS (
        SELECT
            E.PNC_LOSS_SK
            , MIN(E.FACT_EFFECTIVE_TS) AS OPEN_TS
            , MIN(E.FACT_EFFECTIVE_DT) AS OPEN_DT
        FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
        WHERE E.XPO_ORIGL_OPEN_QTY > 0 OR E.XPO_ORIGL_CLS_QTY > 0
        GROUP BY ALL
        HAVING OPEN_DT >= DATEADD(MONTH, -60, CURRENT_DATE)
    )
    
, FAXC AS (
        SELECT *
        FROM (
        SELECT
            FC.PNC_LOSS_SK
            , FC.FACT_EFFECTIVE_TS AS CLOSE_TS
            , FC.FACT_EFFECTIVE_DT AS CLOSE_DT
        FROM (
            SELECT  *
            --This code is set up to handle an issue with CV_LOSS_EXPOSURE, in which some GW exposures have Orig Close without Orig Open--
            , CASE WHEN YEAR(XPO_ORIGL_OPEN_DT) = 1800 AND INIT_VER_IND = 'Y' THEN 1 ELSE XPO_ORIGL_OPEN_QTY END AS ORIG_OPEN_QTY
            FROM    PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE
            INNER JOIN OPEN_DT USING (PNC_LOSS_SK)
            WHERE   CLM_GRP_LEV_1_DC = 'TOTAL PROPERTY'
            AND NOT (
                        ORIG_OPEN_QTY=0 
                        AND XPO_REOP_QTY=0 
                        AND XPO_ORIGL_CLS_QTY=0 
                        AND XPO_RECL_QTY=0)
            QUALIFY (    
                  SUM(ORIG_OPEN_QTY) OVER (PARTITION BY PNC_LOSS_SK ORDER BY FACT_EFFECTIVE_TS ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
                + SUM(XPO_REOP_QTY)       OVER (PARTITION BY PNC_LOSS_SK ORDER BY FACT_EFFECTIVE_TS ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
                - SUM(XPO_ORIGL_CLS_QTY)  OVER (PARTITION BY PNC_LOSS_SK ORDER BY FACT_EFFECTIVE_TS ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
                - SUM(XPO_RECL_QTY)       OVER (PARTITION BY PNC_LOSS_SK ORDER BY FACT_EFFECTIVE_TS ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
                ) = 0
        ) FC
        QUALIFY ROW_NUMBER () OVER (PARTITION BY FC.PNC_LOSS_SK ORDER BY FC.FACT_EFFECTIVE_TS ASC) = 1)
        WHERE CLOSE_DT >= DATEADD(YEAR, -2, DATE_TRUNC('YEAR',CURRENT_DATE))
    )
    
,  OPEN_TO_CLOSE AS 
        ( 
        SELECT  L.PNC_LOSS_SK,
                L.NI_MBR_NR,
                L.LOSS_RPT_SEQ_NR,
                L.SOURCE_SYSTEM,
                L.LOSS_CAU_DC,
                L.LOSS_CAU_SUBTYP_DC,
                L.CNTC_METH_DC,
                L.PNC_LINE_OF_BUS_DC,
                L.CAT_IND,
                L.LOSS_LOC_CD,
                L.LOSS_SEVR_RTNG_CD,
                O.OPEN_DT                                                       AS BEGIN_TOLLGATE_DT,
                C.CLOSE_DT                                                      AS END_TOLLGATE_DT,
                (C.CLOSE_DT - O.OPEN_DT)                                         AS CYCLE_TIME_DAYS,
                (TIMEDIFF(MIN,O.OPEN_TS, C.CLOSE_TS))/60                        AS CYCLE_TIME_HOURS,            
                'OPEN TO CLOSE'                                                 AS CT_TYPE
        FROM    PPNCCWH.CWH_CLAIMS.CV_LOSS AS L
        INNER JOIN OPEN_DT O ON L.PNC_LOSS_SK = O.PNC_LOSS_SK
        INNER JOIN FAXC C ON L.PNC_LOSS_SK = C.PNC_LOSS_SK
        WHERE   L.CUR_VER_IND = 'Y'
                AND L.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-')
        )
        
, OPEN_TO_PAY AS 
        ( 
        SELECT  L.PNC_LOSS_SK,
                L.NI_MBR_NR,
                L.LOSS_RPT_SEQ_NR,
                L.SOURCE_SYSTEM,
                L.LOSS_CAU_DC,
                L.LOSS_CAU_SUBTYP_DC,
                L.CNTC_METH_DC,
                L.PNC_LINE_OF_BUS_DC,
                L.CAT_IND,
                L.LOSS_LOC_CD,
                L.LOSS_SEVR_RTNG_CD,
                O.OPEN_DT                                                       AS BEGIN_TOLLGATE_DT,
                DATE(A.FACT_EFFECTIVE_TS)                                       AS END_TOLLGATE_DT,
                (DATE(A.FACT_EFFECTIVE_TS) - O.OPEN_DT)                         AS CYCLE_TIME_DAYS,
                (TIMEDIFF(MIN,O.OPEN_TS, A.FACT_EFFECTIVE_TS))/60               AS CYCLE_TIME_HOURS,            
                'OPEN TO PAY'                                                   AS CT_TYPE
        FROM    PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION AS A
        JOIN    PPNCCWH.CWH_CLAIMS.CV_LOSS AS L USING (LOSS_VER_SK)
        INNER JOIN OPEN_DT O ON L.PNC_LOSS_SK = O.PNC_LOSS_SK
        WHERE   A.ALLOC_STD_INDM_AMT > 0 
                AND L.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-')
                AND O.OPEN_DT <= A.FACT_EFFECTIVE_DT
        QUALIFY ROW_NUMBER () OVER (PARTITION BY A.PNC_LOSS_SK ORDER BY A.FACT_EFFECTIVE_TS ASC) = 1
                AND A.FACT_EFFECTIVE_DT >= DATEADD(YEAR, -2, DATE_TRUNC('YEAR',CURRENT_DATE))
        ) 
, CYCLE_TIME AS
        (
        SELECT * FROM OPEN_TO_CLOSE UNION 
        SELECT * FROM OPEN_TO_PAY
        )
, COVERAGES AS
        (
        SELECT  CC.PNC_LOSS_SK,
        CC.PNC_PROD_CTGY_NM,
                CC.COVERAGES
        FROM    (
                SELECT  C.PNC_LOSS_SK,
                C.PNC_PROD_CTGY_NM,
                        LISTAGG(DISTINCT C.COVERAGE,',')
                            WITHIN GROUP (ORDER BY C.COVERAGE ASC) 
                            OVER (PARTITION BY C.PNC_LOSS_SK) 
                        AS COVERAGES
                FROM    (
                        SELECT DISTINCT 
                                E.PNC_LOSS_SK,
                                P.PNC_PROD_CTGY_NM,
                                CASE    
                                    WHEN E.CLM_GRP_LEV_2_DC = 'TOTAL FIRST PARTY' AND E.CLM_GRP_LEV_4_DC = 'DWELLING'         THEN 'A'
                                    WHEN E.CLM_GRP_LEV_2_DC = 'TOTAL FIRST PARTY' AND E.CLM_GRP_LEV_4_DC = 'OTHER STRUCTURES' THEN 'B'
                                    WHEN E.CLM_GRP_LEV_2_DC = 'TOTAL FIRST PARTY' AND E.CLM_GRP_LEV_4_DC = 'UPP'              THEN 'C'                            
                                    WHEN E.CLM_GRP_LEV_2_DC = 'TOTAL FIRST PARTY' AND E.CLM_GRP_LEV_4_DC = 'LOSS OF USE'      THEN 'D'
                                    WHEN E.CLM_GRP_LEV_2_DC = 'TOTAL THIRD PARTY' AND E.CLM_GRP_LEV_4_DC = 'BODILY INJURY'    THEN 'E'                            
                                    WHEN E.CLM_GRP_LEV_2_DC = 'TOTAL THIRD PARTY' AND E.CLM_GRP_LEV_4_DC = 'PROPERTY DAMAGE'  THEN 'E'
                                    WHEN E.CLM_GRP_LEV_2_DC = 'TOTAL THIRD PARTY' AND E.CLM_GRP_LEV_4_DC = 'MEDICAL PAYMENTS' THEN 'F'
                                    ELSE 'O' END 
                                AS COVERAGE
                        FROM    PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE AS E
                        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LS ON LS.PNC_LOSS_SK = E.PNC_LOSS_SK
                        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY P ON P.LOSS_POLICY_VER_SK = LS.LOSS_POLICY_VER_SK
    
                        WHERE   E.CUR_VER_IND = 'Y'
                        AND LS.CUR_VER_IND = 'Y'
                                AND E.CLM_GRP_LEV_1_DC = 'TOTAL PROPERTY'
                                AND E.PNC_LOSS_SK IN (SELECT DISTINCT PNC_LOSS_SK FROM CYCLE_TIME)
                        ) AS C
                ) AS CC
        GROUP BY 1,2,3
        )
, COMBINE AS
        (
        SELECT      T.*,
                    NVL(V.COVERAGES,'O') AS COVERAGES,
                    V.PNC_PROD_CTGY_NM,
                    DATE_TRUNC('MONTH',T.END_TOLLGATE_DT) AS END_TOLLGATE_MO,
                    CASE 
                        WHEN T.CNTC_METH_DC IN ('MOBILE','INTERNET') AND T.CYCLE_TIME_HOURS <= 24
                        THEN 0 ELSE T.CYCLE_TIME_DAYS END
                    AS CYCLE_TIME_ADJUST,
                    CASE 
                        WHEN CYCLE_TIME_ADJUST > 69 THEN '>69' 
                        ELSE TO_CHAR(CYCLE_TIME_ADJUST) 
                        END
                    AS CYCLE_TIME_CAPPED,
                    CASE 
                        WHEN CYCLE_TIME_ADJUST BETWEEN 00 AND 07 THEN '00-07'
                        WHEN CYCLE_TIME_ADJUST BETWEEN 08 AND 14 THEN '08-14'
                        WHEN CYCLE_TIME_ADJUST BETWEEN 15 AND 21 THEN '15-21'
                        WHEN CYCLE_TIME_ADJUST BETWEEN 22 AND 28 THEN '22-28'
                        WHEN CYCLE_TIME_ADJUST BETWEEN 29 AND 35 THEN '29-35'
                        WHEN CYCLE_TIME_ADJUST BETWEEN 36 AND 42 THEN '36-42'
                        WHEN CYCLE_TIME_ADJUST BETWEEN 43 AND 49 THEN '43-49'
                        WHEN CYCLE_TIME_ADJUST BETWEEN 50 AND 56 THEN '50-56'
                        WHEN CYCLE_TIME_ADJUST BETWEEN 57 AND 63 THEN '57-63'
                        WHEN CYCLE_TIME_ADJUST      >= 64        THEN '64-69+'
                        END
                    AS CYCLE_TIME_GROUP
        FROM        CYCLE_TIME AS T
        LEFT JOIN   COVERAGES  AS V USING (PNC_LOSS_SK)
        )
    SELECT *
    FROM COMBINE
)

, MOM_OTP_CALC AS (
    SELECT
        END_TOLLGATE_MO AS AS_OF_DT
        , ROUND(COUNT(CASE WHEN CYCLE_TIME_ADJUST <= 14 THEN PNC_LOSS_SK END)/COUNT(PNC_LOSS_SK),3) AS OPEN_TO_PAY_CT
        , ROUND((OPEN_TO_PAY_CT - LAG(OPEN_TO_PAY_CT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng
    FROM PROP_CYCLE_TIME
    WHERE END_TOLLGATE_MO >= DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -1))
        AND END_TOLLGATE_MO < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
        AND CT_TYPE = 'OPEN TO PAY'
    GROUP BY ALL
)

, YOY_OTP_CALC AS (
    SELECT
        END_TOLLGATE_MO AS AS_OF_DT
        , ROUND(COUNT(CASE WHEN CYCLE_TIME_ADJUST <= 14 THEN PNC_LOSS_SK END)/COUNT(PNC_LOSS_SK),3) AS OPEN_TO_PAY_CT
        , NULL AS MoM_Pct_Chng
        , ROUND((OPEN_TO_PAY_CT - LAG(OPEN_TO_PAY_CT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS YoY_Pct_Chng
    FROM PROP_CYCLE_TIME
    WHERE END_TOLLGATE_MO IN (
            DATE_TRUNC('month', CURRENT_DATE),
            DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -12))
            )
        AND CT_TYPE = 'OPEN TO PAY'
    GROUP BY ALL
)

, MOM_OTC_CALC AS (
    SELECT
        END_TOLLGATE_MO AS AS_OF_DT
        , ROUND(COUNT(CASE WHEN CYCLE_TIME_ADJUST <= 30 THEN PNC_LOSS_SK END)/COUNT(PNC_LOSS_SK),3) AS OPEN_TO_CLOSE_CT
        , ROUND((OPEN_TO_CLOSE_CT - LAG(OPEN_TO_CLOSE_CT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng
    FROM PROP_CYCLE_TIME
    WHERE END_TOLLGATE_MO >= DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -1))
        AND END_TOLLGATE_MO < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
        AND CT_TYPE = 'OPEN TO CLOSE'
    GROUP BY ALL
)

, YOY_OTC_CALC AS (
    SELECT
        END_TOLLGATE_MO AS AS_OF_DT
        , ROUND(COUNT(CASE WHEN CYCLE_TIME_ADJUST <= 30 THEN PNC_LOSS_SK END)/COUNT(PNC_LOSS_SK),3) AS OPEN_TO_CLOSE_CT
        , NULL AS MoM_Pct_Chng
        , ROUND((OPEN_TO_CLOSE_CT - LAG(OPEN_TO_CLOSE_CT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS YoY_Pct_Chng
    FROM PROP_CYCLE_TIME
    WHERE END_TOLLGATE_MO IN (
            DATE_TRUNC('month', CURRENT_DATE),
            DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -12))
            )
        AND CT_TYPE = 'OPEN TO CLOSE'
    GROUP BY ALL
)

, YTD_OTP_CALC AS (
    SELECT
        YEAR(END_TOLLGATE_MO) AS AS_OF_DT
        , ROUND(COUNT(CASE WHEN CYCLE_TIME_ADJUST <= 14 THEN PNC_LOSS_SK END)/COUNT(PNC_LOSS_SK),3) AS OPEN_TO_PAY_CT
        , NULL AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng
    FROM PROP_CYCLE_TIME
    WHERE YEAR(END_TOLLGATE_MO) = YEAR(CURRENT_DATE)
        AND CT_TYPE = 'OPEN TO PAY'
    GROUP BY ALL
)

, YTD_OTC_CALC AS (
    SELECT
        YEAR(END_TOLLGATE_MO) AS AS_OF_DT
        , ROUND(COUNT(CASE WHEN CYCLE_TIME_ADJUST <= 30 THEN PNC_LOSS_SK END)/COUNT(PNC_LOSS_SK),3) AS OPEN_TO_CLOSE_CT
        , NULL AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng
    FROM PROP_CYCLE_TIME
    WHERE YEAR(END_TOLLGATE_MO) = YEAR(CURRENT_DATE)
        AND CT_TYPE = 'OPEN TO CLOSE'
    GROUP BY ALL
)

, ALE_CYCLE_TIME AS (
    Select LAST_DAY(E.XPO_ORIGL_CLS_DT) AS EXP_CLOSE_MONTH,
        L.NI_MBR_NR,
        lpad(L.loss_rpt_seq_nr,3) as loss_rpt_seq_nr,
        E.XPO_ORIGL_OPEN_DT,
        E.XPO_ORIGL_CLS_DT,
        E.XPO_INS_SPF_CNP_CD,
        (E.XPO_ORIGL_CLS_DT - E.XPO_ORIGL_OPEN_DT) AS LOU_OPEN_TO_CLOSE_CT
        , SUM(A.ALLOC_STD_INDM_AMT) AS LOU_TOT_INDEMNITY
        , L.CAT_IND
        , L.LOSS_CAU_CD
        , L.LOSS_CAU_SUBTYP_DC
        , L.CAT_DISP_NM
        , L.LOSS_LOC_CD
        , L.LOSS_LOC_DC
        , CASE WHEN CAT_DISP_NM in ('20250111', '20250112') THEN 'CA Wildfires' ELSE 'Other ALE' END AS CAT_GROUPING
        FROM PPNCCWH.CWH_CLAIMS.CV_LOSS L
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E on L.PNC_LOSS_SK = E.PNC_LOSS_SK AND E.CUR_VER_IND = 'Y'
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION A ON A.LOSS_EXPOSURE_SK = E.LOSS_EXPOSURE_SK AND A.FACT_EFFECTIVE_DT <= E.XPO_ORIGL_CLS_DT
    WHERE   
        L.CUR_VER_IND = 'Y'
        AND L.PNC_LINE_OF_BUS_CD = 'HOM'
        AND E.XPO_INS_SPF_CNP_CD IN ('LOSS OF USE', 'HOMLossOfUse', 'RPILossOfUse') 
        AND DATE(E.XPO_ORIGL_CLS_DT) BETWEEN '2023-01-01' AND CURRENT_DATE
    GROUP BY ALL
 )

, MOM_CA_ALE_CALC AS (
    SELECT
        'Loss of Use Exposure Cycle Time - CA Wildfire' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , LAST_DAY(XPO_ORIGL_CLS_DT) AS ASOFDATE
        , ROUND(AVG(LOU_OPEN_TO_CLOSE_CT)) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
    FROM ALE_CYCLE_TIME
    WHERE ASOFDATE >= DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 0))
        AND CAT_GROUPING = 'CA Wildfires'
    GROUP BY ALL

    UNION ALL
    
    SELECT
        'Loss of Use Exposure Cycle Time - CA Wildfire Indemity' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , LAST_DAY(XPO_ORIGL_CLS_DT) AS ASOFDATE
        , ROUND(AVG(LOU_TOT_INDEMNITY)) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
    FROM ALE_CYCLE_TIME
    WHERE ASOFDATE >= DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 0))
        AND CAT_GROUPING = 'CA Wildfires'
    GROUP BY ALL
)

, MOM_Other_CALC AS (
    SELECT
        'Loss of Use Exposure Cycle Time - Other ALE' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , LAST_DAY(XPO_ORIGL_CLS_DT) AS ASOFDATE
        , ROUND(AVG(LOU_OPEN_TO_CLOSE_CT)) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
    FROM ALE_CYCLE_TIME
    WHERE ASOFDATE >= DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 0))
        AND CAT_GROUPING = 'Other ALE'
    GROUP BY ALL

    UNION ALL
    
    SELECT
        'Loss of Use Exposure Cycle Time - Other ALE Indemity' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , LAST_DAY(XPO_ORIGL_CLS_DT) AS ASOFDATE
        , ROUND(AVG(LOU_TOT_INDEMNITY)) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
    FROM ALE_CYCLE_TIME
    WHERE ASOFDATE >= DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 0))
        AND CAT_GROUPING = 'Other ALE'
    GROUP BY ALL
)


, YTD_CA_ALE_CALC AS (
    SELECT
        'Loss of Use Exposure Cycle Time - CA Wildfire - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , ROUND(AVG(LOU_OPEN_TO_CLOSE_CT)) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
    FROM ALE_CYCLE_TIME
    WHERE YEAR(XPO_ORIGL_CLS_DT) = YEAR(CURRENT_DATE)
        AND CAT_GROUPING = 'CA Wildfires'
    GROUP BY ALL

    UNION ALL
    
    SELECT
        'Loss of Use Exposure Cycle Time - CA Wildfire Indemity - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , ROUND(AVG(LOU_TOT_INDEMNITY)) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
    FROM ALE_CYCLE_TIME
    WHERE YEAR(XPO_ORIGL_CLS_DT) = YEAR(CURRENT_DATE)
        AND CAT_GROUPING = 'CA Wildfires'
    GROUP BY ALL
)

, YTD_Other_ALE_CALC AS (
    SELECT
        'Loss of Use Exposure Cycle Time - Other ALE - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , ROUND(AVG(LOU_OPEN_TO_CLOSE_CT)) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
    FROM ALE_CYCLE_TIME
    WHERE YEAR(XPO_ORIGL_CLS_DT) = YEAR(CURRENT_DATE)
        AND CAT_GROUPING = 'Other ALE'
    GROUP BY ALL

    UNION ALL
    
    SELECT
        'Loss of Use Exposure Cycle Time - Other ALE Indemity - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , ROUND(AVG(LOU_TOT_INDEMNITY)) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
    FROM ALE_CYCLE_TIME
    WHERE YEAR(XPO_ORIGL_CLS_DT) = YEAR(CURRENT_DATE)
        AND CAT_GROUPING = 'Other ALE'
    GROUP BY ALL
)
---------------------MSAT for injury and property ------------------------
,MSAT_Inj_Prop AS (
    with combined_msat as (
        select 'ao' as LOB
            ,date(a.SURVEY_RECORDED_CT_TS) as Survey_Response_DT_MSAT
            ,NULL AS TTB_prop_experience_ind
            ,case when a.AC_OVRL_AU_ADJ_MSAT_NR IS NOT NULL AND a.AC_OVRL_AU_ADJ_MSAT_NR >8 then 1 else 0 end as TTB_ao_adj_msat_ind
            ,NULL AS TTB_prop_adj_msat_ind
            ,case when a.CLM_COMB_INJ_IND = 'Y' then 'Injury' else 'Non-Injury' end as Injury
        
        
         
         FROM IPENTPNCMSATSD.CUSTFEEDBACK_TO_PNC.SV_AUTO_CLAIMS a
        WHERE date(a.SURVEY_RECORDED_CT_TS) >= TRUNC(ADD_MONTHS(CURRENT_DATE,-13),'MONTH')
        
        union all
        
        select 'prop' as LOB
            ,date(p.SURVEY_RECORDED_CT_TS) as Survey_Response_DT_MSAT
            ,p.SURVEY_RESPONSE_ID
            ,NULL AS TTB_ao_adj_msat_ind
            ,case when p.PC_Q5_USAA_ADJ_MBR_STFY_NR IS NOT NULL AND p.PC_Q5_USAA_ADJ_MBR_STFY_NR >8 then 1 else 0 end as TTB_prop_adj_msat_ind
            ,'N/A' as Injury
        
            
        FROM IPENTPNCMSATSD.CUSTFEEDBACK_TO_PNC.SV_PROPERTY_CLAIMS p
        WHERE date(p.SURVEY_RECORDED_CT_TS) >= TRUNC(ADD_MONTHS(CURRENT_DATE,-13),'MONTH')
        
        )
    
    select 
        lob
        ,Survey_Response_DT_MSAT
        ,Injury
        ,sum(case when lob ='ao' then 1 else 0 end) as AO_surveys 
        ,sum(case when lob ='prop' then 1 else 0 end) as Prop_surveys 
        ,sum(TTB_ao_adj_msat_ind) as TTB_ao_adj_msat
        ,sum(TTB_prop_adj_msat_ind) as TTB_PROP_ADJ_MSAT
    
    
    from combined_msat
    GROUP BY ALL
)

, MOM_PROP_MSAT AS (
    SELECT
        LAST_DAY(Survey_Response_DT_MSAT) AS AS_OF_DT
        , ROUND(SUM(TTB_PROP_ADJ_MSAT)/SUM(Prop_surveys),3) AS PROP_MSAT
        , ROUND((PROP_MSAT - LAG(PROP_MSAT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng
    FROM MSAT_Inj_Prop
    WHERE AS_OF_DT >= DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -1))
        AND AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
    GROUP BY ALL
)
, YOY_PROP_MSAT AS (    
    SELECT
        LAST_DAY(Survey_Response_DT_MSAT) AS AS_OF_DT
        , ROUND(SUM(TTB_PROP_ADJ_MSAT)/SUM(Prop_surveys),3) AS PROP_MSAT
        , NULL AS MoM_Pct_Chng
        , ROUND((PROP_MSAT - LAG(PROP_MSAT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS YoY_Pct_Chng
    FROM MSAT_Inj_Prop
    WHERE AS_OF_DT IN (
            LAST_DAY(DATE_TRUNC('month', CURRENT_DATE)),
            LAST_DAY(DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -12)))
            )
    GROUP BY ALL
)

, YTD_PROP_MSAT AS (    
    SELECT
        YEAR(Survey_Response_DT_MSAT) AS AS_OF_DT
        , ROUND(SUM(TTB_PROP_ADJ_MSAT)/SUM(Prop_surveys),3) AS PROP_MSAT
    FROM MSAT_Inj_Prop
    WHERE AS_OF_DT = YEAR(CURRENT_DATE)
    GROUP BY ALL
)

, MOM_INJ_MSAT AS (
    SELECT
        LAST_DAY(Survey_Response_DT_MSAT) AS AS_OF_DT
        , ROUND(SUM(TTB_ao_adj_msat)/SUM(AO_surveys),3) AS AUTO_MSAT
        , ROUND((AUTO_MSAT - LAG(AUTO_MSAT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng
        , Injury
    FROM MSAT_Inj_Prop
    WHERE AS_OF_DT >= DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -1))
        AND AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
        AND Injury = 'Injury'
    GROUP BY ALL
    
)
, YOY_INJ_MSAT AS (    
    SELECT
        LAST_DAY(Survey_Response_DT_MSAT) AS AS_OF_DT
        , ROUND(SUM(TTB_ao_adj_msat)/SUM(AO_surveys),3) AS AUTO_MSAT
        , NULL AS MoM_Pct_Chng
        , ROUND((AUTO_MSAT - LAG(AUTO_MSAT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS YoY_Pct_Chng
        , Injury
    FROM MSAT_Inj_Prop
    WHERE AS_OF_DT IN (
            LAST_DAY(DATE_TRUNC('month', CURRENT_DATE)),
            LAST_DAY(DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -12)))
            )
        AND Injury = 'Injury'
    GROUP BY ALL
)

, YTD_INJ_MSAT AS (    
    SELECT
        YEAR(Survey_Response_DT_MSAT) AS AS_OF_DT
        , ROUND(SUM(TTB_ao_adj_msat)/SUM(AO_surveys),3) AS AUTO_MSAT
        , INJURY
    FROM MSAT_Inj_Prop
    WHERE AS_OF_DT = YEAR(CURRENT_DATE)
        AND Injury = 'Injury'
    GROUP BY ALL
)

, MOM_xINJ_MSAT AS (
    SELECT
        LAST_DAY(Survey_Response_DT_MSAT) AS AS_OF_DT
        , ROUND(SUM(TTB_ao_adj_msat)/SUM(AO_surveys),3) AS AUTO_MSAT
        , ROUND((AUTO_MSAT - LAG(AUTO_MSAT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS MoM_Pct_Chng
        , NULL AS YoY_Pct_Chng
        , Injury
    FROM MSAT_Inj_Prop
    WHERE AS_OF_DT >= DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -1))
        AND AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
        AND Injury = 'Non-Injury'
    GROUP BY ALL
    
)

, YOY_xINJ_MSAT AS (    
    SELECT
        LAST_DAY(Survey_Response_DT_MSAT) AS AS_OF_DT
        , ROUND(SUM(TTB_ao_adj_msat)/SUM(AO_surveys),3) AS AUTO_MSAT
        , NULL AS MoM_Pct_Chng
        , ROUND((AUTO_MSAT - LAG(AUTO_MSAT) OVER (ORDER BY DATE_TRUNC('month', AS_OF_DT)))*100,1) AS YoY_Pct_Chng
        , Injury
    FROM MSAT_Inj_Prop
    WHERE AS_OF_DT IN (
            LAST_DAY(DATE_TRUNC('month', CURRENT_DATE)),
            LAST_DAY(DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, -12)))
            )
        AND Injury = 'Non-Injury'
    GROUP BY ALL
)

, YTD_xINJ_MSAT AS (    
    SELECT
        YEAR(Survey_Response_DT_MSAT) AS AS_OF_DT
        , ROUND(SUM(TTB_ao_adj_msat)/SUM(AO_surveys),3) AS AUTO_MSAT
        , INJURY
    FROM MSAT_Inj_Prop
    WHERE AS_OF_DT = YEAR(CURRENT_DATE)
        AND Injury = 'Non-Injury'
    GROUP BY ALL
)
-----------------------------Early settle metric --------------------------------

, ATTY_BI_UMBI_CT AS ( -- shared attorney-added lookup (was computed twice inside CURRENT_EXPO_CT)
SELECT 
MIN(PTY.ATTY_ADD_DT) AS PTY_ADD_DT
,MIN(CASE WHEN XPO.XPO_ATTY_REP_IND = 'N' THEN NULL ELSE XPO.XPO_ATTY_ADD_DT END) AS XPO_ADD_DT
,LEAST_IGNORE_NULLS(XPO_ADD_DT,PTY_ADD_DT) AS ATTY_ADD_DT
,XPO.LOSS_EXPOSURE_SK
,XPO.PNC_LOSS_SK
,MAX(CASE WHEN (PTY.ATTY_REP_IND = 'Y' OR XPO.XPO_ATTY_REP_IND = 'Y') THEN 'Y' ELSE 'N' END) AS ATTY_REP_IND
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE XPO
LEFT JOIN (SELECT 
        LOSS_PARTY_SK,
        ATTY_REP_IND,
        MIN(FACT_EFFECTIVE_DT) AS ATTY_ADD_DT
        FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY
        WHERE ATTY_REP_IND = 'Y'
        GROUP BY ALL) PTY ON XPO.LOSS_PARTY_SK = PTY.LOSS_PARTY_SK
WHERE XPO.CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
GROUP BY ALL
)
,  CURRENT_EXPO_CT as(
  SELECT EXPO.XPO_ORIGL_OPEN_DT
  ,LAST_DAY(EXPO.XPO_ORIGL_OPEN_DT) XPO_ORIGL_OPEN_DT_EOM
  ,LOSS.LOSS_LOC_CD
  ,POL.BASE_LOC_CD
  ,EXPO.CLM_GRP_LEV_5_DC
  ,LOSS.REC_SYS_ORIG_CD
  ,DATEADD(DAY, 30, EXPO.XPO_ORIGL_OPEN_DT) AS XPO_ORIGL_OPEN_DT_30daylag  
  ,OPEN_AA.XPO_ACT_AGT_EMP_NR
  ,EXPO.XPO_ORIGL_CLS_DT
  ,ATTY.ATTY_ADD_DT
  ,FIRSTLIAB_DT
  ,EXPO.PNC_LOSS_SK
  ,EXPO.LOSS_PARTY_SK
  ,LOSS.PRI_CLM_HND_EMP_NR
  ,LOSS_OFFR_ACTN_AGNT_EMP_NR
  ,FIRST_OFFER_DT
  ,FIRST_OFFER_AMOUNT
  ,FIRST_SETTLE_DT    
  ,FIRST_SETTLE_AMOUNT    
  ,FIRST_SETTLE_EMPLOYEE
  ,FCWP_DT
  ,BI_FCWP_QTY
  ,UMBI_FCWP_QTY
  ,UIM_FCWP_QTY
  ,UM_FCWP_QTY
  ,FCWP_XPO_OWN_EMP_NR
  ,EXPO.XPO_OWN_EMP_NR AS EXPO_XPO_OWN_EMP_NR
  ,CASE WHEN EXPO.XPO_PEND_IND = 'Y' THEN 1 ELSE 0 END PENDING_QTY -- added for pending counts
  ,IFF(BI_FCWP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, FCWP_DT) <= 15, 1, 0) AS BI_early_settlement_15day_qty
  ,IFF(BI_FCWP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, FCWP_DT) <= 30 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, FCWP_DT) > 15, 1, 0) AS BI_early_settlement_15to30day_qty
  ,IFF(BI_FCWP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, FCWP_DT) <= 60 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, FCWP_DT) > 30, 1, 0) AS BI_early_settlement_30to60day_qty
  ,IFF(UMBI_FCWP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, FCWP_DT) <= 30, 1, 0) AS UMBI_early_settlement_30day_qty
  ,IFF(UMBI_FCWP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, FCWP_DT) <= 60, 1, 0) AS UMBI_early_settlement_60day_qty
  ,CWOP_DT
  ,BI_CWOP_QTY 
  ,UMBI_CWOP_QTY
  ,UIM_CWOP_QTY
  ,UM_CWOP_QTY
  ,CWOP_XPO_OWN_EMP_NR
  ,IFF(BI_CWOP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, CWOP_DT) <= 15, 1, 0) AS BI_early_settlement_15day_cwop_qty
  ,IFF(BI_CWOP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, CWOP_DT) <= 30 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, CWOP_DT) > 15, 1, 0) AS BI_early_settlement_15to30day_cwop_qty
  ,IFF(BI_CWOP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, CWOP_DT) <= 60 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, CWOP_DT) > 30, 1, 0) AS BI_early_settlement_30to60day_cwop_qty
  ,IFF(UMBI_CWOP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, CWOP_DT) <= 30, 1, 0) AS UMBI_early_settlement_30day_cwop_qty
  ,IFF(UMBI_CWOP_QTY = 1 AND TIMESTAMPDIFF('DAY', EXPO.XPO_ORIGL_OPEN_DT, CWOP_DT) <= 60, 1, 0) AS UMBI_early_settlement_60day_cwop_qty
  ,LOST_TO_SUIT_DT
  ,LTS.XPO_OWN_EMP_NR AS LTS_XPO_OWN_EMP_NR
  ,LTS.BI_LOSTTOSUIT_QTY
  ,LTS.UMBI_LOSTTOSUIT_QTY
  ,TIMESTAMPDIFF('DAY', FNOL_DT, FIRSTLIAB_DT) FNOL_TO_ORIG_LIAB
  ,TIMESTAMPDIFF('DAY', FIRSTLIAB_DT, FIRST_OFFER_DT) ORIG_LIAB_TO_FRST_OFFR
  ,TIMESTAMPDIFF('DAY', FIRST_OFFER_DT, FIRST_SETTLE_DT) FRST_OFFR_TO_SETTLE
  ,CASE WHEN ATTY.ATTY_ADD_DT IS NOT NULL AND ATTY.ATTY_ADD_DT <= EXPO.XPO_ORIGL_OPEN_DT THEN 'Attorney Before Exposure Open'
        WHEN FCWP.FCWP_DT <= XPO_ORIGL_OPEN_DT_30daylag THEN 'Early Settled'
        WHEN ATTY.ATTY_ADD_DT IS NOT NULL AND ATTY.ATTY_ADD_DT <= XPO_ORIGL_OPEN_DT_30daylag THEN 'Lost To Attorney' 
        WHEN XPO_ORIGL_CLS_DT > '1900-01-01' AND XPO_ORIGL_CLS_DT <= XPO_ORIGL_OPEN_DT_30daylag THEN 'CWOP'
        ELSE 'Open and Pending' END Status_at_30_days          
    ,IFF (EXPO.CLM_GRP_LEV_5_DC = 'BI', 1, 0) AS BI_XPO_ORIGL_OPEN_QTY
  ,IFF (EXPO.CLM_GRP_LEV_5_DC = 'UMBI', 1, 0) AS UMBI_XPO_ORIGL_OPEN_QTY
  ,LTA_OWNER.LTA_XPO_OWN_EMP_NR
  ,EXPO.LOSS_EXPOSURE_SK
  ,LOSS.NI_MBR_NR || '-' || LOSS.LOSS_RPT_SEQ_NR AS CLAIM_NUMBER-- claim number for research REMOVE AFTER
  ,IFF(ATTY.ATTY_REP_IND = 'Y', timestampdiff('day', EXPO.XPO_ORIGL_OPEN_DT, ATTY.ATTY_ADD_DT), 0) as org_open_to_atty_added_days
  ,IFF(ATTY.ATTY_REP_IND = 'Y' and org_open_to_atty_added_days BETWEEN 0 AND 30, 1, 0) as atty_rep_30days
    ,CASE WHEN ATTY.ATTY_REP_IND = 'Y' AND ATTY.ATTY_ADD_DT <= EXPO.XPO_ORIGL_OPEN_DT THEN 'Attorney Before Exposure Open'
                                WHEN ATTY.ATTY_REP_IND = 'Y' AND ATTY.ATTY_ADD_DT > EXPO.XPO_ORIGL_OPEN_DT THEN 'Lost To Attorney After Exposure Open' 
                                ELSE 'No Attorney' END LostToAttorney_EXP_OPEN
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE           EXPO
    INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS          LOSS  ON EXPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY     PARTY ON PARTY.LOSS_PARTY_SK = EXPO.LOSS_PARTY_SK AND PARTY.CUR_VER_IND = 'Y'
    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY    POL   ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK

--ATTORNEY ADDED
LEFT JOIN ATTY_BI_UMBI_CT ATTY ON EXPO.LOSS_EXPOSURE_SK = ATTY.LOSS_EXPOSURE_SK
     
--LTA EXPOSURE OWNER
LEFT JOIN (
SELECT --LOSS_PARTY_SK
LOSS_EXPOSURE_SK
,LTA_XPO_OWN_EMP_NR
FROM
(SELECT 
ATTY_PREP.ATTY_ADD_DT
,ATTY_PREP.ATTY_REP_IND
,EXPO.LOSS_EXPOSURE_SK
,EXPO.FACT_EFFECTIVE_TS
,EXPO.XPO_OWN_EMP_NR AS LTA_XPO_OWN_EMP_NR
-- ,ATTY_PREP.LOSS_PARTY_SK
,IFF(EXPO.FACT_EFFECTIVE_DT <= ATTY_PREP.ATTY_ADD_DT, 1, 0) LOGIC
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPO 
 INNER JOIN
          ATTY_BI_UMBI_CT ATTY_PREP ON EXPO.LOSS_EXPOSURE_SK = ATTY_PREP.LOSS_EXPOSURE_SK
  WHERE CLM_GRP_LEV_5_DC IN ('BI', 'UMBI') 
  AND ATTY_PREP.ATTY_REP_IND = 'Y'
)
WHERE LOGIC = 1
QUALIFY ROW_NUMBER() OVER (PARTITION BY LOSS_EXPOSURE_SK ORDER BY FACT_EFFECTIVE_TS DESC ) = 1
)LTA_OWNER
ON EXPO.LOSS_EXPOSURE_SK=LTA_OWNER.LOSS_EXPOSURE_SK


--INITIAL EXPOSURE OPEN AA 
LEFT JOIN(SELECT 
XPO_ACT_AGT_EMP_NR
,LOSS_EXPOSURE_SK
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
WHERE CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
    AND XPO_ORIGL_OPEN_QTY = 1
) OPEN_AA ON OPEN_AA.LOSS_EXPOSURE_SK = EXPO.LOSS_EXPOSURE_SK

  
--LIABILITY DETERMINED
LEFT JOIN(SELECT PNC_LOSS_SK, MIN(FACT_EFFECTIVE_DT) AS FIRSTLIAB_DT 
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS 
WHERE LIAB_ASMT_STAT_DC = 'COMPLETE'
GROUP BY 1
) LIAB ON EXPO.PNC_LOSS_SK = LIAB.PNC_LOSS_SK 
   

--FCWP
LEFT JOIN (
     SELECT EXPO.FACT_EFFECTIVE_DT AS FCWP_DT
           ,XPO_OWN_EMP_NR AS FCWP_XPO_OWN_EMP_NR
           ,EXPO.LOSS_EXPOSURE_SK
           ,CASE WHEN POL.BASE_LOC_CD IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND UM_UIM_AFLT_CLMT_DC IN ('UIM', 'Underinsured') THEN 1
            WHEN POL.BASE_LOC_CD IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI' 
             AND UM_UIM_AFLT_CLMT_DC = '-' AND XPO_INS_SPF_CNP_DC like 'UNDERINSURED%' THEN 1

            WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND XPO_INS_SPF_CNP_DC like 'UNDERINSURED%' THEN 1
            WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI' 
             AND UM_UIM_AFLT_CLMT_DC IN ('UIM', 'Underinsured') THEN 1
            WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI' 
             AND UM_UIM_AFLT_CLMT_DC IN ('-') AND COST_CTGY_DC like 'UNDERINSURED%' THEN 1 
            else 0 END as UIM_IND

           ,CASE WHEN POL.BASE_LOC_CD IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND UM_UIM_AFLT_CLMT_DC IN ('UM', 'Uninsured') THEN 1
            WHEN POL.BASE_LOC_CD IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI' 
             AND UM_UIM_AFLT_CLMT_DC = '-' AND XPO_INS_SPF_CNP_DC like 'UNINSURED%' THEN 1

            WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND XPO_INS_SPF_CNP_DC like 'UNINSURED %' THEN 1
            WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI'  
             AND UM_UIM_AFLT_CLMT_DC IN ('UM', 'Uninsured') THEN 1 
            WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI'  
             AND UM_UIM_AFLT_CLMT_DC IN ('-') AND (COST_CTGY_DC like 'UNINSURED%' or COST_CTGY_DC like 'COMBINED%' or COST_CTGY_DC like 'SUPPLEMENTARY%') THEN 1 
            else 0 END as UM_IND
           ,IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_FCWP_QTY, 0) AS BI_FCWP_QTY
           ,IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_FCWP_QTY, 0) AS UMBI_FCWP_QTY
           ,IFF(CLM_GRP_LEV_5_DC = 'UMBI' AND UIM_IND = 1, XPO_FCWP_QTY, 0) AS UIM_FCWP_QTY
           ,IFF(CLM_GRP_LEV_5_DC = 'UMBI' AND UM_IND = 1, XPO_FCWP_QTY, 0) AS UM_FCWP_QTY
     FROM "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_EXPOSURE" EXPO
     left join "PPNCCWH"."CWH_CLAIMS"."CV_LOSS"      LOSS  ON LOSS.LOSS_VER_SK = EXPO.LOSS_VER_SK
     left join PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY     POL   On LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK
     -- INNER JOIN (
     LEFT JOIN (
-- first standard indemnity payment for the exposure
            SELECT
             ALLOC_STD_INDM_AMT
            ,UM_UIM_AFLT_CLMT_DC
            ,COST_CTGY_DC
            ,FACT_EFFECTIVE_TS
            ,LOSS_EXPOSURE_SK
            FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION
            WHERE
            ALLOC_STD_INDM_AMT <> 0
            qualify row_number() over (partition by loss_exposure_sk order by fact_effective_ts asc) = 1
            ) ALLO ON EXPO.LOSS_EXPOSURE_SK = ALLO.LOSS_EXPOSURE_SK AND ALLO.FACT_EFFECTIVE_TS BETWEEN XPO_ORIGL_OPEN_TS AND EXPO.FACT_EFFECTIVE_TS 
            WHERE 
            CLM_GRP_LEV_5_DC IN ('BI', 'UMBI') 
            AND XPO_FCWP_QTY = 1) FCWP ON EXPO.LOSS_EXPOSURE_SK = FCWP.LOSS_EXPOSURE_SK

--CWOP
LEFT JOIN (
SELECT E.FACT_EFFECTIVE_DT AS CWOP_DT
      ,XPO_OWN_EMP_NR AS CWOP_XPO_OWN_EMP_NR
      ,E.LOSS_EXPOSURE_SK
      ,CASE WHEN POL.BASE_LOC_CD IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND UM_UIM_AFLT_CLMT_DC IN ('UIM', 'UnderINsured') THEN 1
            WHEN POL.BASE_LOC_CD IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') 
             AND CLM_GRP_LEV_5_DC = 'UMBI' AND UM_UIM_AFLT_CLMT_DC = '-' AND XPO_INS_SPF_CNP_DC like 'UNDERINSURED%' THEN 1

           WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND XPO_INS_SPF_CNP_DC like 'UNDERINSURED%' THEN 1
           WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI' 
            AND UM_UIM_AFLT_CLMT_DC IN ('UIM', 'Underinsured') THEN 1
           WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI'  
            AND UM_UIM_AFLT_CLMT_DC IN ('-') AND COST_CTGY_DC like 'UNDERINSURED%' THEN 1 
           ELSE 0 END as UIM_IND

     ,CASE WHEN POL.BASE_LOC_CD IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND UM_UIM_AFLT_CLMT_DC IN ('UM', 'Uninsured') THEN 1
           WHEN POL.BASE_LOC_CD IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI' 
            AND UM_UIM_AFLT_CLMT_DC = '-' AND XPO_INS_SPF_CNP_DC like 'UNINSURED%' THEN 1
           WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND XPO_INS_SPF_CNP_DC like 'UNINSURED %' THEN 1
           WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI'  
            AND UM_UIM_AFLT_CLMT_DC IN ('UM', 'Uninsured') THEN 1 
           WHEN POL.BASE_LOC_CD NOT IN ('WA', 'FL', 'LA', 'CA', 'NV', 'AL', 'CO', 'TN', 'MS', 'OK', 'OR', 'OH', 'KS', 'ME', 'RI', 'WY', 'NH', 'ME', 'RI', 'WY', 'NH') AND CLM_GRP_LEV_5_DC = 'UMBI'  
            AND UM_UIM_AFLT_CLMT_DC IN ('-') AND (COST_CTGY_DC like 'UNINSURED%' or COST_CTGY_DC like 'COMBINED%' or COST_CTGY_DC like 'SUPPLEMENTARY%') THEN 1 
           ELSE 0 END as UM_IND
      ,IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_ORIGL_CLOS_WO_PAY_QTY, 0) as BI_CWOP_QTY
      ,IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_ORIGL_CLOS_WO_PAY_QTY, 0) as UMBI_CWOP_QTY
      ,IFF(CLM_GRP_LEV_5_DC = 'UMBI' AND UIM_IND = 1, XPO_ORIGL_CLOS_WO_PAY_QTY, 0) as UIM_CWOP_QTY
      ,IFF(CLM_GRP_LEV_5_DC = 'UMBI' AND UM_IND = 1, XPO_ORIGL_CLOS_WO_PAY_QTY, 0) as UM_CWOP_QTY
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS        loss on LOSS.LOSS_VER_SK = E.LOSS_VER_SK
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY pol on LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK
LEFT JOIN (
-- first standard indemnity payment for the exposure
SELECT
ALLOC_STD_INDM_AMT
,UM_UIM_AFLT_CLMT_DC
,COST_CTGY_DC
,FACT_EFFECTIVE_TS
,LOSS_EXPOSURE_SK
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION
WHERE
ALLOC_STD_INDM_AMT <> 0 OR ALLOC_GROSS_INDM_AMT <> 0 
qualify row_number() over (partition by loss_exposure_sk order by fact_effective_ts asc) = 1
) ALLO ON E.LOSS_EXPOSURE_SK = ALLO.LOSS_EXPOSURE_SK AND ALLO.FACT_EFFECTIVE_TS BETWEEN XPO_ORIGL_OPEN_TS AND E.FACT_EFFECTIVE_TS
WHERE CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
AND XPO_ORIGL_CLOS_WO_PAY_QTY = '1'

) CWOP ON EXPO.LOSS_EXPOSURE_SK = CWOP.LOSS_EXPOSURE_SK 
  
--FIRST OFFER
LEFT JOIN 
(SELECT PNC_LOSS_SK
        ,LOSS_PARTY_SK
        ,DATE(LOSS_OFFR_CREA_TS) AS FIRST_OFFER_DT
        ,LOSS_OFFR_USD_AMT AS FIRST_OFFER_AMOUNT
        ,LOSS_OFFR_ACTN_AGNT_EMP_NR 
        ,ROW_NUMBER() OVER (PARTITION BY OFF.PNC_LOSS_SK, OFF.LOSS_PARTY_SK ORDER BY LOSS_OFFR_SEQ_NR) RN
  FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_OFFER OFF
WHERE LOSS_OFFR_SUBTYP_DC = 'OFFER' AND LOSS_OFFR_TYPE_DC = 'INJURY SETTLEMENT' AND LOSS_OFFR_USD_AMT > 0
) FIRST_OFF ON EXPO.PNC_LOSS_SK = FIRST_OFF.PNC_LOSS_SK AND EXPO.LOSS_PARTY_SK = FIRST_OFF.LOSS_PARTY_SK AND FIRST_OFF.RN = 1  

--FIRST SETTLEMENT
LEFT JOIN
(SELECT PNC_LOSS_SK
        ,LOSS_PARTY_SK
        ,DATE(LOSS_OFFR_CREA_TS) AS FIRST_SETTLE_DT         
        ,LOSS_OFFR_ACTN_AGNT_EMP_NR AS FIRST_SETTLE_EMPLOYEE
        ,LOSS_OFFR_USD_AMT AS FIRST_SETTLE_AMOUNT        
        ,ROW_NUMBER() OVER (PARTITION BY PNC_LOSS_SK, LOSS_PARTY_SK ORDER BY FACT_EFFECTIVE_TS) RN
  FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_OFFER OFF
WHERE LOSS_OFFR_STAT_DC IN ('ACCEPTED', 'ACCEPTED DIGITALLY') AND LOSS_OFFR_TYPE_DC = 'INJURY SETTLEMENT'
) FIRSTSETT ON EXPO.PNC_LOSS_SK = FIRSTSETT.PNC_LOSS_SK AND EXPO.LOSS_PARTY_SK = FIRSTSETT.LOSS_PARTY_SK AND FIRSTSETT.RN = 1
  
--LOST TO SUIT
LEFT JOIN
   (SELECT FACT_EFFECTIVE_DT AS LOST_TO_SUIT_DT
          ,PNC_LOSS_SK
          ,XPO_OWN_EMP_NR
          ,LOSS_EXPOSURE_SK
          ,datediff(day,XPO_ORIGL_OPEN_DT,FACT_EFFECTIVE_DT) DAYS_OPENTOLWST
          ,CASE WHEN clm_grp_lev_5_dc = 'BI' AND DAYS_OPENTOLWST>30 THEN 1 ELSE 0 END AS BI_LOSTTOSUIT_QTY
          ,CASE WHEN clm_grp_lev_5_dc = 'UMBI' AND DAYS_OPENTOLWST>30 THEN 1 ELSE 0 END AS UMBI_LOSTTOSUIT_QTY
    FROM  PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE  
    WHERE clm_grp_lev_5_dc IN ('UMBI', 'BI') 
    AND XPO_LWST_EXST_IND='Y'
    QUALIFY ROW_NUMBER() OVER (PARTITION BY LOSS_EXPOSURE_SK ORDER BY FACT_EFFECTIVE_DT ASC)=1
) LTS ON EXPO.LOSS_EXPOSURE_SK = LTS.LOSS_EXPOSURE_SK

  WHERE 
    EXPO.CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
    AND EXPO.CUR_VER_IND = 'Y'
    AND EXPO.XPO_STAT_DC <> 'VOID'
    AND EXPO.fact_effective_dt >= date(year(date(current_date()))-3 || '-01-01')
    AND LOSS.PNC_LINE_OF_BUS_DC  = 'PERSONAL AUTO'
    )

--PREPPING METRICS SO I CAN FULL JOIN EVERYTHING TOGETHER 
,OPENS AS (
SELECT XPO_ORIGL_OPEN_DT AS AS_OF_DATE
    ,XPO_ORIGL_OPEN_DT_EOM AS END_OF_MONTH
    ,BASE_LOC_CD
    ,LOSS_LOC_CD
    ,REC_SYS_ORIG_CD
    ,XPO_ACT_AGT_EMP_NR AS WORKER_PARTY_ID
    ,SUM(BI_XPO_ORIGL_OPEN_QTY) TOTAL_BI_XPO_ORIGL_OPEN_QTY
    ,SUM(UMBI_XPO_ORIGL_OPEN_QTY) TOTAL_UMBI_XPO_ORIGL_OPEN_QTY
  FROM CURRENT_EXPO_CT
     GROUP BY 1,2,3,4,5,6
  )

,OPEN_EXCL AS (
SELECT XPO_ORIGL_OPEN_DT AS AS_OF_DATE
    ,XPO_ORIGL_OPEN_DT_EOM AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD
    ,REC_SYS_ORIG_CD
    ,XPO_ACT_AGT_EMP_NR AS WORKER_PARTY_ID
    ,SUM(BI_XPO_ORIGL_OPEN_QTY) BI_XPO_ORIGL_OPEN_QTY
    ,SUM(UMBI_XPO_ORIGL_OPEN_QTY) UMBI_XPO_ORIGL_OPEN_QTY
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6
  )
  
,OPEN_LAG15D AS (
SELECT DATEADD(DAY, 15, XPO_ORIGL_OPEN_DT) AS AS_OF_DATE
    ,LAST_DAY(AS_OF_DATE) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD    
    ,REC_SYS_ORIG_CD
    ,XPO_ACT_AGT_EMP_NR AS WORKER_PARTY_ID
    ,SUM(BI_XPO_ORIGL_OPEN_QTY) BI_XPO_ORIGL_OPEN_QTY_15DLAG
    --,SUM(UMBI_XPO_ORIGL_OPEN_QTY) UMBI_XPO_ORIGL_OPEN_QTY_15DLAG
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6
  )

  ,OPEN_LAG1MO AS (
SELECT DATEADD(DAY, 30, XPO_ORIGL_OPEN_DT) AS AS_OF_DATE
    ,LAST_DAY(AS_OF_DATE) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD    
    ,REC_SYS_ORIG_CD
    ,XPO_ACT_AGT_EMP_NR AS WORKER_PARTY_ID
    ,SUM(UMBI_XPO_ORIGL_OPEN_QTY) UMBI_XPO_ORIGL_OPEN_QTY_1MOLAG
    ,SUM(BI_XPO_ORIGL_OPEN_QTY) BI_XPO_ORIGL_OPEN_QTY_1MOLAG
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6
  )

  ,OPEN_LAG2MO AS (
SELECT DATEADD(DAY, 60, XPO_ORIGL_OPEN_DT) AS AS_OF_DATE
    ,LAST_DAY(AS_OF_DATE) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD    
    ,REC_SYS_ORIG_CD
    ,XPO_ACT_AGT_EMP_NR AS WORKER_PARTY_ID
    ,SUM(UMBI_XPO_ORIGL_OPEN_QTY) UMBI_XPO_ORIGL_OPEN_QTY_2MOLAG
    ,SUM(BI_XPO_ORIGL_OPEN_QTY) BI_XPO_ORIGL_OPEN_QTY_2MOLAG
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6
  )
  
,ES AS (
SELECT XPO_ORIGL_OPEN_DT AS AS_OF_DATE
    ,XPO_ORIGL_OPEN_DT_EOM AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD    
    ,REC_SYS_ORIG_CD
    ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15day_qty END) AS BI_ES15day_QTY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15to30day_qty END) AS BI_ES15to30day_QTY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_30to60day_qty END) AS BI_ES30to60day_QTY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI'THEN UMBI_early_settlement_30day_qty ELSE 0 END) AS UM_ES30day_QTY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI'THEN UMBI_early_settlement_60day_qty ELSE 0 END) AS UM_ES60day_QTY
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'

     GROUP BY 1,2,3,4,5,6
  ) 

,ES_COUNTS AS (
SELECT FCWP_DT AS AS_OF_DATE
    ,LAST_DAY(FCWP_DT) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD    
    ,REC_SYS_ORIG_CD
    ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15day_qty END) AS BI_ES15day_COUNTS_ONLY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15to30day_qty END) AS BI_ES15to30day_COUNTS_ONLY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_30to60day_qty END) AS BI_ES30to60day_COUNTS_ONLY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI'THEN UMBI_early_settlement_30day_qty ELSE 0 END) AS UM_ES30day_COUNTS_ONLY

  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'

     GROUP BY 1,2,3,4,5,6
  ) 

,ES_CWOP AS (
SELECT CWOP_DT AS AS_OF_DATE
    ,LAST_DAY(CWOP_DT) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD    
    ,REC_SYS_ORIG_CD
    ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15day_cwop_qty END) AS BI_ES15day_CWOP_COUNTS_ONLY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15to30day_cwop_qty END) AS BI_ES15to30day_CWOP_COUNTS_ONLY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_30to60day_cwop_qty END) AS BI_ES30to60day_CWOP_COUNTS_ONLY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI'THEN UMBI_early_settlement_30day_cwop_qty ELSE 0 END) AS UM_ES30day_CWOP_COUNTS_ONLY

    FROM CURRENT_EXPO_CT
    WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'

       GROUP BY 1,2,3,4,5,6
) 

,ES_LAG15D AS (
SELECT DATEADD(DAY, 15, XPO_ORIGL_OPEN_DT) AS AS_OF_DATE
    ,LAST_DAY(AS_OF_DATE) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD    
    ,REC_SYS_ORIG_CD
    ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15day_qty END) AS BI_ES_QTY_15DLAG 
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6
  )


,ES_LAG1MO AS (
SELECT DATEADD(DAY, 30, XPO_ORIGL_OPEN_DT) AS AS_OF_DATE
    ,LAST_DAY(AS_OF_DATE) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD    
    ,REC_SYS_ORIG_CD
    ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI'THEN UMBI_early_settlement_30day_qty ELSE 0 END) AS UM_ES30Day_QTY_1MOLAG
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15to30day_qty ELSE 0 END) AS BI_ES15to30_QTY_1MOLAG
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15day_qty END) AS BI_ES15Day_QTY_1MOLAG 
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6
  )


  ,ES_LAG2MO AS (
SELECT DATEADD(DAY, 60, XPO_ORIGL_OPEN_DT) AS AS_OF_DATE
    ,LAST_DAY(AS_OF_DATE) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD    
    ,REC_SYS_ORIG_CD
    ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI'THEN UMBI_early_settlement_60day_qty ELSE 0 END) AS UM_ES60Day_QTY_2MOLAG
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_30to60day_qty ELSE 0 END) AS BI_ES30to60_QTY_2MOLAG
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15to30day_qty ELSE 0 END) AS BI_ES15to30_QTY_2MOLAG
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'THEN BI_early_settlement_15day_qty END) AS BI_ES15Day_QTY_2MOLAG 
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6
  )


  ,ES_PREP AS (SELECT COALESCE(ES.AS_OF_DATE, ES_COUNTS.AS_OF_DATE, ES_LAG15D.AS_OF_DATE, ES_LAG1MO.AS_OF_DATE, ES_LAG2MO.AS_OF_DATE, ES_CWOP.AS_OF_DATE) AS_OF_DATE
  ,COALESCE(ES.END_OF_MONTH, ES_COUNTS.END_OF_MONTH, ES_LAG15D.END_OF_MONTH, ES_LAG1MO.END_OF_MONTH, ES_LAG2MO.END_OF_MONTH, ES_CWOP.END_OF_MONTH) END_OF_MONTH
  ,COALESCE(ES.LOSS_LOC_CD, ES_COUNTS.LOSS_LOC_CD, ES_LAG15D.LOSS_LOC_CD,ES_LAG1MO.LOSS_LOC_CD, ES_LAG2MO.LOSS_LOC_CD, ES_CWOP.LOSS_LOC_CD) LOSS_LOC_CD
  ,COALESCE(ES.BASE_LOC_CD, ES_COUNTS.BASE_LOC_CD, ES_LAG15D.BASE_LOC_CD,ES_LAG1MO.BASE_LOC_CD, ES_LAG2MO.BASE_LOC_CD, ES_CWOP.BASE_LOC_CD) BASE_LOC_CD  
  ,COALESCE(ES.REC_SYS_ORIG_CD, ES_COUNTS.REC_SYS_ORIG_CD, ES_LAG15D.REC_SYS_ORIG_CD,ES_LAG1MO.REC_SYS_ORIG_CD,ES_LAG2MO.REC_SYS_ORIG_CD, ES_CWOP.REC_SYS_ORIG_CD) REC_SYS_ORIG_CD
  ,COALESCE(ES.WORKER_PARTY_ID, ES_COUNTS.WORKER_PARTY_ID, ES_LAG15D.WORKER_PARTY_ID, ES_LAG1MO.WORKER_PARTY_ID, ES_LAG2MO.WORKER_PARTY_ID, ES_CWOP.WORKER_PARTY_ID) WORKER_PARTY_ID
  ,NVL(ES.BI_ES15day_QTY, 0) BI_ES15day_QTY
  ,NVL(ES.UM_ES30day_QTY, 0) UM_ES30day_QTY
  ,NVL(ES.UM_ES60day_QTY, 0) UM_ES60day_QTY
  ,NVL(ES.BI_ES15to30day_QTY, 0) BI_ES15to30day_QTY
  ,NVL(ES.BI_ES30to60day_QTY, 0) BI_ES30to60day_QTY
  ,NVL(ES_LAG15D.BI_ES_QTY_15DLAG, 0) BI_ES_QTY_15DLAG
--  ,NVL(ES_LAG15D.UM_ES_QTY_15DLAG, 0) UM_ES_QTY_15DLAG
  ,NVL(ES_LAG1MO.UM_ES30Day_QTY_1MOLAG, 0) UM_ES30Day_QTY_1MOLAG
  ,NVL(ES_LAG1MO.BI_ES15to30_QTY_1MOLAG, 0) BI_ES15to30_QTY_1MOLAG
  ,NVL(ES_LAG1MO.BI_ES15Day_QTY_1MOLAG, 0) BI_ES15Day_QTY_1MOLAG
  ,NVL(ES_LAG2MO.UM_ES60Day_QTY_2MOLAG, 0) UM_ES60Day_QTY_2MOLAG
  ,NVL(ES_LAG2MO.BI_ES30to60_QTY_2MOLAG, 0) BI_ES30to60_QTY_2MOLAG
  ,NVL(ES_LAG2MO.BI_ES15to30_QTY_2MOLAG, 0) BI_ES15to30_QTY_2MOLAG
  ,NVL(ES_LAG2MO.BI_ES15Day_QTY_2MOLAG, 0) BI_ES15Day_QTY_2MOLAG
  ,NVL(ES_COUNTS.BI_ES15day_COUNTS_ONLY, 0) BI_ES15Day_COUNTS_ONLY
  ,NVL(ES_COUNTS.BI_ES15to30day_COUNTS_ONLY, 0) BI_ES15to30Day_COUNTS_ONLY
  ,NVL(ES_COUNTS.BI_ES30to60day_COUNTS_ONLY, 0) BI_ES30to60Day_COUNTS_ONLY
  ,NVL(ES_COUNTS.UM_ES30day_COUNTS_ONLY, 0) UM_ES30Day_COUNTS_ONLY
  ,NVL(ES_CWOP.BI_ES15day_CWOP_COUNTS_ONLY, 0) BI_ES15day_CWOP_COUNTS_ONLY
  ,NVL(ES_CWOP.BI_ES15to30day_CWOP_COUNTS_ONLY, 0) BI_ES15to30day_CWOP_COUNTS_ONLY
  ,NVL(ES_CWOP.BI_ES30to60day_CWOP_COUNTS_ONLY, 0) BI_ES30to60day_CWOP_COUNTS_ONLY
  ,NVL(ES_CWOP.UM_ES30day_CWOP_COUNTS_ONLY, 0) UM_ES30day_CWOP_COUNTS_ONLY
  
  FROM ES
  FULL JOIN ES_COUNTS ON ES.AS_OF_DATE = ES_COUNTS.AS_OF_DATE
  AND ES.END_OF_MONTH = ES_COUNTS.END_OF_MONTH
  AND ES.LOSS_LOC_CD = ES_COUNTS.LOSS_LOC_CD
  AND ES.BASE_LOC_CD = ES_COUNTS.BASE_LOC_CD  
  AND ES.REC_SYS_ORIG_CD = ES_COUNTS.REC_SYS_ORIG_CD
  AND ES.WORKER_PARTY_ID = ES_COUNTS.WORKER_PARTY_ID
  
  FULL JOIN ES_LAG15D ON ES.AS_OF_DATE = ES_LAG15D.AS_OF_DATE
  AND ES.END_OF_MONTH = ES_LAG15D.END_OF_MONTH
  AND ES.LOSS_LOC_CD = ES_LAG15D.LOSS_LOC_CD
  AND ES.BASE_LOC_CD = ES_LAG15D.BASE_LOC_CD  
  AND ES.REC_SYS_ORIG_CD = ES_LAG15D.REC_SYS_ORIG_CD
  AND ES.WORKER_PARTY_ID = ES_LAG15D.WORKER_PARTY_ID

  FULL JOIN ES_LAG1MO ON ES.AS_OF_DATE = ES_LAG1MO.AS_OF_DATE
  AND ES.END_OF_MONTH = ES_LAG1MO.END_OF_MONTH
  AND ES.LOSS_LOC_CD = ES_LAG1MO.LOSS_LOC_CD
  AND ES.BASE_LOC_CD = ES_LAG1MO.BASE_LOC_CD  
  AND ES.REC_SYS_ORIG_CD = ES_LAG1MO.REC_SYS_ORIG_CD
  AND ES.WORKER_PARTY_ID = ES_LAG1MO.WORKER_PARTY_ID

  FULL JOIN ES_LAG2MO ON ES.AS_OF_DATE = ES_LAG2MO.AS_OF_DATE
  AND ES.END_OF_MONTH = ES_LAG2MO.END_OF_MONTH
  AND ES.LOSS_LOC_CD = ES_LAG2MO.LOSS_LOC_CD
  AND ES.BASE_LOC_CD = ES_LAG2MO.BASE_LOC_CD 
  AND ES.REC_SYS_ORIG_CD = ES_LAG2MO.REC_SYS_ORIG_CD
  AND ES.WORKER_PARTY_ID = ES_LAG2MO.WORKER_PARTY_ID

  FULL JOIN ES_CWOP ON ES.AS_OF_DATE = ES_CWOP.AS_OF_DATE
  AND ES.END_OF_MONTH = ES_CWOP.END_OF_MONTH
  AND ES.LOSS_LOC_CD = ES_CWOP.LOSS_LOC_CD
  AND ES.BASE_LOC_CD = ES_CWOP.BASE_LOC_CD  
  AND ES.REC_SYS_ORIG_CD = ES_CWOP.REC_SYS_ORIG_CD
  AND ES.WORKER_PARTY_ID = ES_CWOP.WORKER_PARTY_ID
) 


,LTA AS (
SELECT XPO_ORIGL_OPEN_DT AS AS_OF_DATE
    ,XPO_ORIGL_OPEN_DT_EOM AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD
    ,REC_SYS_ORIG_CD
    ,LTA_XPO_OWN_EMP_NR AS WORKER_PARTY_ID
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' THEN atty_rep_30days ELSE 0 END) AS BI_LOST_TO_ATTY_QTY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI' THEN atty_rep_30days ELSE 0 END) AS UMBI_LOST_TO_ATTY_QTY
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6
  ) 
  
  ,LTA_LAG AS (
SELECT DATEADD(DAY, 30, XPO_ORIGL_OPEN_DT) AS AS_OF_DATE
    ,LAST_DAY(AS_OF_DATE) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD
    ,REC_SYS_ORIG_CD 
    ,LTA_XPO_OWN_EMP_NR AS WORKER_PARTY_ID
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' THEN atty_rep_30days ELSE 0 END) AS BI_LOST_TO_ATTY_QTY_1MOLAG
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI' THEN atty_rep_30days ELSE 0 END) AS UMBI_LOST_TO_ATTY_QTY_1MOLAG
  FROM CURRENT_EXPO_CT
  WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6
  ) 


--GETTING THE CURRENT VERSION OF THE PROP SECTION II EXPOSURE 
, PROP_PREP AS (
SELECT EXPO.XPO_ORIGL_OPEN_DT
  ,LAST_DAY(EXPO.XPO_ORIGL_OPEN_DT) XPO_ORIGL_OPEN_DT_EOM
  ,LOSS.LOSS_LOC_CD
  ,POL.BASE_LOC_CD
  ,LOSS.REC_SYS_ORIG_CD
  ,OPEN_AA.XPO_ACT_AGT_EMP_NR
  ,1 AS PSECII_XPO_ORIGL_OPEN_QTY
  ,LTA_OWNER.LTA_XPO_OWN_EMP_NR
    ,CASE WHEN ATTY.ATTY_REP_IND = 'Y' AND ATTY.ATTY_ADD_DT <= EXPO.XPO_ORIGL_OPEN_DT THEN 'Attorney Before Exposure Open'
                                WHEN ATTY.ATTY_REP_IND = 'Y' AND ATTY.ATTY_ADD_DT > EXPO.XPO_ORIGL_OPEN_DT THEN 'Lost To Attorney After Exposure Open' 
                                ELSE 'No Attorney' END LostToAttorney_EXP_OPEN
  ,IFF(ATTY.ATTY_REP_IND = 'Y', timestampdiff('day', EXPO.XPO_ORIGL_OPEN_DT, ATTY.ATTY_ADD_DT), 0) as org_open_to_atty_added_days
  ,IFF(ATTY.ATTY_REP_IND = 'Y' and org_open_to_atty_added_days BETWEEN 0 AND 30, 1, 0) as atty_rep_30days
  ,LTS.PSECII_LOSTTOSUIT_QTY
  ,LTS.XPO_OWN_EMP_NR AS LTS_XPO_OWN_EMP_NR
  ,LOST_TO_SUIT_DT
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPO
    INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS          LOSS  ON EXPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY     PARTY ON PARTY.LOSS_PARTY_SK = EXPO.LOSS_PARTY_SK AND PARTY.CUR_VER_IND = 'Y'
    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY    POL   ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK  
  
--ATTORNEY ADDED
LEFT JOIN (
SELECT 
MIN(PTY.ATTY_ADD_DT) AS PTY_ADD_DT
,MIN(CASE WHEN XPO.XPO_ATTY_REP_IND = 'N' THEN NULL ELSE XPO.XPO_ATTY_ADD_DT END) AS XPO_ADD_DT
,LEAST_IGNORE_NULLS(XPO_ADD_DT,PTY_ADD_DT) AS ATTY_ADD_DT
,XPO.LOSS_EXPOSURE_SK
,XPO.PNC_LOSS_SK
,MAX(CASE WHEN (PTY.ATTY_REP_IND = 'Y' OR XPO.XPO_ATTY_REP_IND = 'Y') THEN 'Y' ELSE 'N' END) AS ATTY_REP_IND
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE XPO
INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON XPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
LEFT JOIN (SELECT 
        LOSS_PARTY_SK,
        ATTY_REP_IND,
        MIN(FACT_EFFECTIVE_DT) AS ATTY_ADD_DT
        FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY
        WHERE ATTY_REP_IND = 'Y'
        GROUP BY ALL) PTY ON XPO.LOSS_PARTY_SK = PTY.LOSS_PARTY_SK
WHERE LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') 
    AND XPO_INS_SPF_CNP_DC IN ('PERSONAL LIABILITY','LIABILITY')
GROUP BY ALL
) ATTY ON EXPO.LOSS_EXPOSURE_SK = ATTY.LOSS_EXPOSURE_SK


--LTA EXPOSURE OWNER
LEFT JOIN (
SELECT --LOSS_PARTY_SK
LOSS_EXPOSURE_SK
,LTA_XPO_OWN_EMP_NR
FROM
(SELECT 
ATTY_PREP.ATTY_ADD_DT
,ATTY_PREP.ATTY_REP_IND
,EXPO.LOSS_EXPOSURE_SK
,EXPO.FACT_EFFECTIVE_TS
,EXPO.XPO_OWN_EMP_NR AS LTA_XPO_OWN_EMP_NR
-- ,ATTY_PREP.LOSS_PARTY_SK
,IFF(EXPO.FACT_EFFECTIVE_DT <= ATTY_PREP.ATTY_ADD_DT, 1, 0) LOGIC
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPO 
INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON EXPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
INNER JOIN
          (SELECT 
                 MIN(PTY.ATTY_ADD_DT) AS PTY_ADD_DT
                 ,MIN(CASE WHEN XPO.XPO_ATTY_REP_IND = 'N' THEN NULL ELSE XPO.XPO_ATTY_ADD_DT END) AS XPO_ADD_DT
                 ,LEAST_IGNORE_NULLS(XPO_ADD_DT,PTY_ADD_DT) AS ATTY_ADD_DT
                 ,XPO.LOSS_EXPOSURE_SK
                 ,XPO.PNC_LOSS_SK
                 ,MAX(CASE WHEN (PTY.ATTY_REP_IND = 'Y' OR XPO.XPO_ATTY_REP_IND = 'Y') THEN 'Y' ELSE 'N' END) AS ATTY_REP_IND
          FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE XPO
          LEFT JOIN (SELECT 
                         LOSS_PARTY_SK,
                         ATTY_REP_IND,
                         MIN(FACT_EFFECTIVE_DT) AS ATTY_ADD_DT
                         FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY
                     WHERE ATTY_REP_IND = 'Y'
                     GROUP BY ALL
                     ) PTY ON XPO.LOSS_PARTY_SK = PTY.LOSS_PARTY_SK
          GROUP BY ALL
          ) ATTY_PREP ON EXPO.LOSS_EXPOSURE_SK = ATTY_PREP.LOSS_EXPOSURE_SK
WHERE LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') 
     AND XPO_INS_SPF_CNP_DC IN ('PERSONAL LIABILITY','LIABILITY')
     AND ATTY_PREP.ATTY_REP_IND = 'Y'
)
WHERE LOGIC = 1
QUALIFY ROW_NUMBER() OVER (PARTITION BY LOSS_EXPOSURE_SK ORDER BY FACT_EFFECTIVE_TS DESC ) = 1
) LTA_OWNER
ON EXPO.LOSS_EXPOSURE_SK=LTA_OWNER.LOSS_EXPOSURE_SK


--INITIAL EXPOSURE OPEN AA 
LEFT JOIN(SELECT 
XPO_ACT_AGT_EMP_NR
,LOSS_EXPOSURE_SK
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON E.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
WHERE LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') 
     AND XPO_INS_SPF_CNP_DC in('PERSONAL LIABILITY','LIABILITY')
    AND XPO_ORIGL_OPEN_QTY = 1
) OPEN_AA ON OPEN_AA.LOSS_EXPOSURE_SK = EXPO.LOSS_EXPOSURE_SK

LEFT JOIN(SELECT E.FACT_EFFECTIVE_DT AS LOST_TO_SUIT_DT
,E.PNC_LOSS_SK
,XPO_OWN_EMP_NR
,LOSS_EXPOSURE_SK
,datediff(day,XPO_ORIGL_OPEN_DT,E.FACT_EFFECTIVE_DT) DAYS_OPENTOLWST
,IFF (DAYS_OPENTOLWST>30, 1, 0) PSECII_LOSTTOSUIT_QTY
FROM  PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON E.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
WHERE LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') 
     AND XPO_INS_SPF_CNP_DC in('PERSONAL LIABILITY','LIABILITY') 
AND XPO_LWST_EXST_IND='Y'
QUALIFY ROW_NUMBER() OVER (PARTITION BY LOSS_EXPOSURE_SK ORDER BY E.FACT_EFFECTIVE_DT ASC)=1
) LTS ON EXPO.LOSS_EXPOSURE_SK = LTS.LOSS_EXPOSURE_SK

WHERE 
    LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') 
     AND XPO_INS_SPF_CNP_DC in('PERSONAL LIABILITY','LIABILITY')
    AND EXPO.CUR_VER_IND = 'Y'
    AND EXPO.XPO_STAT_DC <> 'VOID'
    AND EXPO.XPO_ORIGL_OPEN_DT >= date(year(date(current_date()))-3 || '-01-01')
    AND ATTY.ATTY_REP_IND = 'Y'
) 

,PROP_LTA AS (SELECT DATEADD(DAY, 30, XPO_ORIGL_OPEN_DT) AS AS_OF_DATE
    ,LAST_DAY(AS_OF_DATE) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD
    ,REC_SYS_ORIG_CD
    ,LTA_XPO_OWN_EMP_NR AS WORKER_PARTY_ID
    ,SUM(atty_rep_30days) AS PSECII_LOST_TO_ATTY_QTY
    FROM PROP_PREP
WHERE LostToAttorney_EXP_OPEN <> 'Attorney Before Exposure Open'
     GROUP BY 1,2,3,4,5,6)
  

,PROP_OPENS AS(SELECT DATEADD(DAY, 30, XPO_ORIGL_OPEN_DT) AS AS_OF_DATE
    ,LAST_DAY(AS_OF_DATE) AS END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD
    ,REC_SYS_ORIG_CD
    ,XPO_ACT_AGT_EMP_NR AS WORKER_PARTY_ID
    ,SUM(PSECII_XPO_ORIGL_OPEN_QTY) AS PSECII_XPO_ORIGL_OPEN_QTY
    FROM PROP_PREP
    GROUP BY 1,2,3,4,5,6

)

,PROP_LTS AS (SELECT LOST_TO_SUIT_DT AS AS_OF_DATE
                  ,LAST_DAY(LOST_TO_SUIT_DT) AS END_OF_MONTH
       ,LOSS_LOC_CD
       ,BASE_LOC_CD
       ,REC_SYS_ORIG_CD
       ,LTS_XPO_OWN_EMP_NR AS WORKER_PARTY_ID
      ,SUM(PSECII_LOSTTOSUIT_QTY) PSECII_LOSTTOSUIT_QTY
FROM PROP_PREP
      GROUP BY 1,2,3,4,5,6
) 
  

  
,FIRST_OFFER AS(SELECT FIRST_OFFER_DT AS AS_OF_DATE
       ,LAST_DAY(FIRST_OFFER_DT) AS END_OF_MONTH
       ,LOSS_LOC_CD
       ,BASE_LOC_CD
       ,REC_SYS_ORIG_CD
       ,LOSS_OFFR_ACTN_AGNT_EMP_NR AS WORKER_PARTY_ID
       ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' AND FIRST_OFFER_DT IS NOT NULL AND FIRST_OFFER_AMOUNT > 0 THEN 1 ELSE 0 END) AS BI_FIRST_OFFER_COUNT
  FROM CURRENT_EXPO_CT

          GROUP BY 1,2,3,4,5,6,6
  ) 
  
,FIRST_OFFER_METRIC AS(SELECT FIRST_OFFER_DT AS AS_OF_DATE
       ,LAST_DAY(FIRST_OFFER_DT) AS END_OF_MONTH
       ,LOSS_LOC_CD
       ,BASE_LOC_CD
       ,REC_SYS_ORIG_CD
       ,LOSS_OFFR_ACTN_AGNT_EMP_NR AS WORKER_PARTY_ID
       ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' AND FIRSTLIAB_DT IS NOT NULL AND FIRST_OFFER_AMOUNT > 0 AND TIMESTAMPDIFF('DAY', XPO_ORIGL_OPEN_DT, FIRST_OFFER_DT) BETWEEN 0 AND 2 THEN 1 ELSE 0 END) AS BI_OPN_TO_INJOFR_2D_QTY
       ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI' AND FIRSTLIAB_DT IS NOT NULL AND FIRST_OFFER_AMOUNT > 0 AND TIMESTAMPDIFF('DAY', XPO_ORIGL_OPEN_DT, FIRST_OFFER_DT) BETWEEN 0 AND 30 THEN 1 ELSE 0 END) AS UMBI_OPN_TO_INJOFR_30D_QTY
  FROM CURRENT_EXPO_CT
     GROUP BY 1,2,3,4,5,6
  ) 
  
  
,LOST_TO_SUIT AS (SELECT LOST_TO_SUIT_DT AS AS_OF_DATE
                  ,LAST_DAY(LOST_TO_SUIT_DT) AS END_OF_MONTH
       ,LOSS_LOC_CD
       ,BASE_LOC_CD
       ,REC_SYS_ORIG_CD
       ,LTS_XPO_OWN_EMP_NR AS WORKER_PARTY_ID
      ,SUM(BI_LOSTTOSUIT_QTY) BI_LOSTTOSUIT_QTY
      ,SUM(UMBI_LOSTTOSUIT_QTY) UMBI_LOSTTOSUIT_QTY
FROM CURRENT_EXPO_CT
      GROUP BY 1,2,3,4,5,6
)

--NET INDEMNITY FOR SEVERITY  
,INDEM AS (SELECT ALLO.FACT_EFFECTIVE_DT AS AS_OF_DATE
    ,LAST_DAY(ALLO.FACT_EFFECTIVE_DT) AS END_OF_MONTH
    ,LOSS.LOSS_LOC_CD
    ,POL.BASE_LOC_CD
    ,ALLO.REC_SYS_ORIG_CD
    ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID
    ,case when XPO_INS_SPF_CNP_DC like 'UNDERINSURED%' then 1
    when XPO_INS_SPF_CNP_DC like any ('%UNINSURED/UNDERINSURED%', '%UNINSURED/ UNDERINSURED%') and UM_UIM_AFLT_CLMT_DC in ('UIM', 'Underinsured') then 1
    when XPO_INS_SPF_CNP_DC like any ('%UNINSURED/UNDERINSURED%', '%UNINSURED/ UNDERINSURED%') and UM_UIM_AFLT_CLMT_DC in ('-') and COST_CTGY_DC like 'UNDERINSURED%' then 1 
    else 0 end as UIM_IND
    ,case when XPO_INS_SPF_CNP_DC like 'UNINSURED %' then 1
    when XPO_INS_SPF_CNP_DC like any ('%UNINSURED/UNDERINSURED%', '%UNINSURED/ UNDERINSURED%') and UM_UIM_AFLT_CLMT_DC in ('UM', 'Uninsured') then 1 
    when XPO_INS_SPF_CNP_DC like any ('%UNINSURED/UNDERINSURED%', '%UNINSURED/ UNDERINSURED%') and UM_UIM_AFLT_CLMT_DC in ('-') and COST_CTGY_DC like 'UNINSURED %' then 1
    else 0 end as UM_IND
    ,SUM (CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI' AND UIM_IND = 1 THEN ALLOC_NET_INDM_AMT ELSE 0 END) AS UIM_NET_INDEMNITY 
    ,SUM (CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI' AND UM_IND = 1 THEN ALLOC_NET_INDM_AMT ELSE 0 END) AS UM_NET_INDEMNITY
    ,SUM (CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI' THEN ALLOC_NET_INDM_AMT ELSE 0 END) AS UMBI_NET_INDEMNITY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' THEN  ALLOC_NET_INDM_AMT ELSE 0 END) AS BI_NET_INDEMNITY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' AND BI_early_settlement_15day_qty = 1 THEN  ALLOC_NET_INDM_AMT ELSE 0 END) AS BI_FCWPin15Days_NET_INDEMNITY
    ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'UMBI' AND UMBI_early_settlement_30day_qty = 1 THEN  ALLOC_NET_INDM_AMT ELSE 0 END) AS UMBI_FCWPin30Days_NET_INDEMNITY
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION ALLO      
       INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPO ON ALLO.LOSS_EXPOSURE_SK = EXPO.LOSS_EXPOSURE_SK AND EXPO.CUR_VER_IND = 'Y'
       INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON EXPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
       LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY    POL   ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK  
  
       --FIRST SETTLEMENT
LEFT JOIN
(SELECT PNC_LOSS_SK
        ,LOSS_PARTY_SK
        ,LOSS_OFFR_ACTN_AGNT_EMP_NR AS FIRST_SETTLE_EMPLOYEE
        ,ROW_NUMBER() OVER (PARTITION BY PNC_LOSS_SK, LOSS_PARTY_SK ORDER BY FACT_EFFECTIVE_TS) RN
  FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_OFFER OFF
WHERE LOSS_OFFR_STAT_DC IN ('ACCEPTED', 'ACCEPTED DIGITALLY') AND LOSS_OFFR_TYPE_DC = 'INJURY SETTLEMENT'
) FIRSTSETT ON EXPO.PNC_LOSS_SK = FIRSTSETT.PNC_LOSS_SK AND EXPO.LOSS_PARTY_SK = FIRSTSETT.LOSS_PARTY_SK AND FIRSTSETT.RN = 1
    --Joins current exposure CTE to identify ES indemnities
LEFT JOIN 
(SELECT LOSS_EXPOSURE_SK
                ,BI_early_settlement_15day_qty
                ,UMBI_early_settlement_30day_qty
        FROM CURRENT_EXPO_CT
        WHERE BI_early_settlement_15day_qty = 1 OR UMBI_early_settlement_30day_qty = 1) curexpo on curexpo.LOSS_EXPOSURE_SK = ALLO.LOSS_EXPOSURE_SK

     WHERE EXPO.CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
    AND ALLO.FACT_EFFECTIVE_DT >= date(year(date(current_date()))-3 || '-01-01') 
    AND LOSS.PNC_LINE_OF_BUS_DC  = 'PERSONAL AUTO'

   GROUP BY 1,2,3,4,5,6,7,8
) 

,FCWP AS(SELECT FCWP_DT AS AS_OF_DATE
           ,LAST_DAY(FCWP_DT) AS END_OF_MONTH
            ,LOSS_LOC_CD
            ,BASE_LOC_CD
            ,REC_SYS_ORIG_CD
           ,FCWP_XPO_OWN_EMP_NR AS WORKER_PARTY_ID
          ,SUM(BI_FCWP_QTY) BI_FCWP_QTY
          ,SUM(CASE WHEN BI_early_settlement_15day_qty = 1 THEN BI_FCWP_QTY ELSE 0 END) BI_FCWPin15Days_QTY
        ,SUM(CASE WHEN UMBI_early_settlement_30day_qty = 1 THEN UMBI_FCWP_QTY ELSE 0 END) UMBI_FCWPin30Days_QTY
          ,SUM(UMBI_FCWP_QTY) UMBI_FCWP_QTY
          ,SUM(UIM_FCWP_QTY) UIM_FCWP_QTY
          ,SUM(UM_FCWP_QTY) UM_FCWP_QTY
    FROM CURRENT_EXPO_CT
   GROUP BY 1,2,3,4,5,6
)

,PROP_FCWP AS
(SELECT EXPO.FACT_EFFECTIVE_DT AS AS_OF_DATE
            ,LAST_DAY(EXPO.FACT_EFFECTIVE_DT) AS END_OF_MONTH
            ,LOSS_LOC_CD
            ,BASE_LOC_CD
            ,REC_SYS_ORIG_CD
            ,XPO_OWN_EMP_NR AS WORKER_PARTY_ID
            ,SUM(XPO_FCWP_QTY) AS PSECII_FCWP_QTY
FROM "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_EXPOSURE" EXPO
INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS          LOSS ON EXPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY    POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK  
WHERE LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') 
AND XPO_INS_SPF_CNP_DC in('PERSONAL LIABILITY','LIABILITY')
AND XPO_FCWP_QTY = 1
GROUP BY ALL) 

,FNOL_LIAB AS (SELECT FIRSTLIAB_DT AS AS_OF_DATE
               ,LAST_DAY(FIRSTLIAB_DT) AS END_OF_MONTH
               ,LOSS_LOC_CD
               ,BASE_LOC_CD
    ,REC_SYS_ORIG_CD
    ,PRI_CLM_HND_EMP_NR AS WORKER_PARTY_ID
,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' AND FNOL_TO_ORIG_LIAB BETWEEN 0 AND 7 THEN 1 ELSE 0 END) AS FNOL_ORIG_LIAB_7DAYS_BI_QTY
,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'AND FNOL_TO_ORIG_LIAB IS NOT NULL THEN 1 ELSE 0 END) AS FNOL_ORIG_LIAB_BI_QTY
    FROM CURRENT_EXPO_CT
   GROUP BY 1,2,3,4,5,6
)


,TRANSFER_OUT AS (SELECT EXPO.FACT_EFFECTIVE_DT AS AS_OF_DATE
                  ,LAST_DAY(EXPO.FACT_EFFECTIVE_DT) AS END_OF_MONTH
                  ,LOSS_LOC_CD
                  ,BASE_LOC_CD
                  ,REC_SYS_ORIG_CD
                  ,EXPO.XPO_PRV_OWNR_EMP_NR AS WORKER_PARTY_ID
,SUM(IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_EMP_TRNF_QTY, 0)) AS UMBI_TRANSFER_OUT_QTY    
,SUM(IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_EMP_TRNF_QTY, 0)) AS BI_TRANSFER_OUT_QTY  
,SUM(XPO_EMP_TRNF_QTY) AS ALL_TRANSFER_OUT_QTY 
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPO
       INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON EXPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
       LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY    POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK  
WHERE EXPO.FACT_EFFECTIVE_DT >= date(year(date(current_date()))-3 || '-01-01') 
AND XPO_EMP_TRNF_QTY = 1
                  GROUP BY 1,2,3,4,5,6
) 

-- NEW EARLY SETTLEMENT DASHBOARD METRICS

,LIAB_OFFR AS (SELECT FIRST_OFFER_DT AS AS_OF_DATE
               ,LAST_DAY(FIRST_OFFER_DT) AS END_OF_MONTH
               ,LOSS_LOC_CD
               ,BASE_LOC_CD
               ,REC_SYS_ORIG_CD
               ,EXPO_XPO_OWN_EMP_NR AS WORKER_PARTY_ID   -- EXP OWN to create ownership of first offer responsibililty. (i.e. if nobody owns it and liab completed long time before, nobody will want to extend first offer and get negative hit)
               ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' AND ORIG_LIAB_TO_FRST_OFFR BETWEEN 0 AND 2 THEN 1 ELSE 0 END) AS LIAB_FRST_OFFR_2DAYS_BI_QTY 
               ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'AND ORIG_LIAB_TO_FRST_OFFR IS NOT NULL THEN 1 ELSE 0 END) AS LIAB_FRST_OFFR_BI_QTY
    FROM CURRENT_EXPO_CT
   GROUP BY 1,2,3,4,5,6
)

,OFFR_STLMT AS (SELECT FIRST_SETTLE_DT AS AS_OF_DATE
               ,LAST_DAY(FIRST_SETTLE_DT) AS END_OF_MONTH
               ,LOSS_LOC_CD
               ,BASE_LOC_CD
               ,REC_SYS_ORIG_CD
               ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID  -- SETTLE ACT AGT to be consistent with other settle metrics
               ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' AND FRST_OFFR_TO_SETTLE BETWEEN 0 AND 7 THEN 1 ELSE 0 END) AS FRST_OFFR_TO_SETTLE_7DAYS_BI_QTY 
               ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'AND FRST_OFFR_TO_SETTLE IS NOT NULL THEN 1 ELSE 0 END) AS FRST_OFFR_TO_SETTLE_BI_QTY
         FROM CURRENT_EXPO_CT
   GROUP BY 1,2,3,4,5,6
)

,FRST_OFFR_AMT AS (
                SELECT FIRST_OFFER_DT AS AS_OF_DATE
               ,LAST_DAY(FIRST_OFFER_DT) AS END_OF_MONTH
               ,LOSS_LOC_CD
               ,BASE_LOC_CD
               ,REC_SYS_ORIG_CD
               ,LOSS_OFFR_ACTN_AGNT_EMP_NR AS WORKER_PARTY_ID  -- OFFER ACT AGT to be consistent with other offer metrics
               ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' AND FIRST_OFFER_DT IS NOT NULL  THEN FIRST_OFFER_AMOUNT ELSE 0 END) AS BI_FRST_OFFR_TOTAL_INDEM
           FROM CURRENT_EXPO_CT
          GROUP BY 1,2,3,4,5,6
)

,FIRST_SETTLE_AMT AS (
      SELECT FIRST_SETTLE_DT AS AS_OF_DATE
         ,LAST_DAY(FIRST_SETTLE_DT) AS END_OF_MONTH
         ,LOSS_LOC_CD
         ,BASE_LOC_CD
         ,REC_SYS_ORIG_CD
         ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID
         ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'and FIRST_SETTLE_DT IS NOT NULL THEN FIRST_SETTLE_AMOUNT END) AS BI_FIRST_SETTLE_AMT
       FROM CURRENT_EXPO_CT
       GROUP BY 1,2,3,4,5,6
       ) 
       
      ,FIRST_SETTLE_COUNT AS(
      SELECT FIRST_SETTLE_DT AS AS_OF_DATE
            ,LAST_DAY(FIRST_SETTLE_DT) AS END_OF_MONTH
            ,LOSS_LOC_CD
            ,BASE_LOC_CD
            ,REC_SYS_ORIG_CD
            ,FIRST_SETTLE_EMPLOYEE AS WORKER_PARTY_ID
            ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI' AND FIRST_SETTLE_DT IS NOT NULL THEN 1 ELSE 0 END) AS BI_SETTLE_COUNT
       FROM CURRENT_EXPO_CT
     
         GROUP BY 1,2,3,4,5,6
       ) 

-- OFFER COUNT- count of offers where the off amount changed from prior offer, excluding $0 offers
,OFFER_METRICS AS(
         SELECT CURRENT_OFFER_CREATED_DT         AS AS_OF_DATE                      
             ,LAST_DAY(CURRENT_OFFER_CREATED_DT) AS END_OF_MONTH                         
             ,LOSS_LOC_CD
             ,BASE_LOC_CD
             ,REC_SYS_ORIG_CD
             ,OFFER_ACTION_AGENT                 AS WORKER_PARTY_ID      
             ,SUM(TOTAL_DAYS_BETW_OFFS)          AS OFFER_CYC_TM_DAYS--PARTY_OFFER_COUNT
             ,SUM(CYCLE_TIME_OFFERS)             AS OFFER_CYC_TM_COUNTS--PARTY_OFFER_COUNT
             ,SUM(OFFER_COUNT)                   AS NEW_OFFER_COUNT--PARTY_OFFER_COUNT       
         FROM (
               SELECT PNC_LOSS_SK
                     ,LOSS_PARTY_SK
                     ,REC_SYS_ORIG_CD
                     ,LOSS_LOC_CD
                     ,BASE_LOC_CD
                     ,CURRENT_OFFER_CREATED_DT
                     ,OFFER_ACTION_AGENT
                     ,SUM(DAYS_BETW_OFFERS)              TOTAL_DAYS_BETW_OFFS
                     ,SUM(OFFER_COUNT_FOR_CYC_TM)        CYCLE_TIME_OFFERS
                     ,SUM(OFFER_INCREASE_COUNT)          OFFER_COUNT                     --new offer on new day  
               FROM (
                        SELECT OFF.PNC_LOSS_SK
                               ,OFF.LOSS_PARTY_SK
                               ,OFF.LOSS_OFFR_SEQ_NR
                               ,EXPO.CLM_GRP_LEV_5_DC
                               ,LOSS.LOSS_LOC_CD
                               ,POL.BASE_LOC_CD
                               ,LOSS.REC_SYS_ORIG_CD
                               ,DATE(OFF.LOSS_OFFR_CREA_TS)                                                                                                          CURRENT_OFFER_CREATED_DT 
                               ,DATE(OFF.LOSS_OFFR_ACPT_TS)                                                                                                          LOSS_OFFR_ACPT_DT
                               ,OFF.LOSS_OFFR_ACTN_AGNT_EMP_NR                                                                                                       OFFER_ACTION_AGENT  
                               ,OFF.LOSS_OFFR_USD_AMT                                                                                                                CURRENT_OFFER_AMT             
                               ,LAG(OFF.LOSS_OFFR_SUBTYP_DC,1,NULL) OVER(PARTITION BY OFF.PNC_LOSS_SK, OFF.LOSS_PARTY_SK ORDER BY OFF.LOSS_OFFR_CREA_TS)             PRIOR_STATUS
                               ,LAG(OFF.LOSS_OFFR_USD_AMT,1,NULL) OVER(PARTITION BY OFF.PNC_LOSS_SK, OFF.LOSS_PARTY_SK ORDER BY OFF.LOSS_OFFR_CREA_TS)               PRIOR_OFFER_AMT
                               ,DATE(LAG(OFF.LOSS_OFFR_CREA_TS,1, NULL) OVER(PARTITION BY OFF.PNC_LOSS_SK, OFF.LOSS_PARTY_SK ORDER BY OFF.LOSS_OFFR_CREA_TS))        PRIOR_OFFER_CREATED_DT
                               ,LAG(OFF.LOSS_OFFR_SEQ_NR,1, NULL) OVER(PARTITION BY OFF.PNC_LOSS_SK, OFF.LOSS_PARTY_SK ORDER BY OFF.LOSS_OFFR_CREA_TS)               PRIOR_OFFER_SEQ_NR                  
                               ,CURRENT_OFFER_AMT - PRIOR_OFFER_AMT                                                                                                  OFFER_INCREASE_AMT
                               ,DATEDIFF(DAYS, PRIOR_OFFER_CREATED_DT, CURRENT_OFFER_CREATED_DT)                                                                     DAYS_BETW_OFFERS
                               ,CASE WHEN OFFER_INCREASE_AMT IS NULL THEN NULL
                                     WHEN OFFER_INCREASE_AMT IS NOT NULL AND DAYS_BETW_OFFERS != 0 THEN 1 ELSE 0 END                                                 OFFER_COUNT_FOR_CYC_TM   --any offer (incl. reiterate), new day 
                               ,CASE WHEN (PRIOR_OFFER_CREATED_DT IS NULL) OR (CURRENT_OFFER_CREATED_DT != PRIOR_OFFER_CREATED_DT 
                                     AND OFFER_INCREASE_AMT > 0) THEN 1 ELSE 0 END                                                                                   OFFER_INCREASE_COUNT   --new offer on new day                    
                         FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_OFFER         OFF  
                         LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS          LOSS ON LOSS.PNC_LOSS_SK = OFF.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
                         LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPO ON EXPO.PNC_LOSS_SK = OFF.PNC_LOSS_SK AND OFF.LOSS_PARTY_SK = EXPO.LOSS_PARTY_SK AND EXPO.CUR_VER_IND = 'Y'
                         LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY   POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK 
                         WHERE OFF.LOSS_OFFR_TYPE_DC = 'INJURY SETTLEMENT' 
                           AND OFF.LOSS_OFFR_SUBTYP_DC not in ('TIME DEMAND', 'DEMAND')
                           AND LOSS_OFFR_SEQ_NR > -1
                           AND OFF.LOSS_OFFR_USD_AMT > 0
                           AND EXPO.CLM_GRP_LEV_5_DC = 'BI'
                   --        AND FACT_EFFECTIVE_DT != CURRENT_OFFER_CREATED_DT
              )
          GROUP BY ALL
            )  
        WHERE AS_OF_DATE >= date(year(date(current_date()))-3 || '-01-01')          
        GROUP BY ALL
        )

,DAY30_STATUS AS (
     SELECT XPO_ORIGL_OPEN_DT_30daylag AS AS_OF_DATE
        ,LAST_DAY(XPO_ORIGL_OPEN_DT_30daylag) AS END_OF_MONTH
        ,LOSS_LOC_CD
        ,BASE_LOC_CD
        ,REC_SYS_ORIG_CD
        ,XPO_ACT_AGT_EMP_NR AS WORKER_PARTY_ID
        ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'and Status_at_30_days = 'Attorney Before Exposure Open' THEN 1 ELSE 0 END) AS DAY_30_ATTY_BEFORE_OPEN_CNT
        ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'and Status_at_30_days = 'Early Settled' THEN 1 ELSE 0 END)                 AS DAY_30_EARLY_SETTLE_CNT
        ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'and Status_at_30_days = 'Lost To Attorney' THEN 1 ELSE 0 END)              AS DAY_30_LOST_TO_ATTY_CNT
        ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'and Status_at_30_days = 'CWOP' THEN 1 ELSE 0 END)                          AS DAY_30_CWOP_CNT    
        ,SUM(CASE WHEN CLM_GRP_LEV_5_DC = 'BI'and Status_at_30_days = 'Open and Pending' THEN 1 ELSE 0 END)              AS DAY_30_OPEN_PEND_CNT        
      FROM CURRENT_EXPO_CT
      GROUP BY 1,2,3,4,5,6
   ) 

-- adding pending qty; pulls median monthly pending counts by exposure owner, by state--
-- validated against auto loss exposure daily pending report --
-- is there a better way to handle the nulls in the final cte ouput? --
,PEND_E AS(SELECT LAST_DAY(AS_OF_DATE) AS AS_OF_DATE
    ,END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD
    ,REC_SYS_ORIG_CD
    ,WORKER_PARTY_ID
    ,MEDIAN(BI_ADJ_PENDING_CNT) AS MED_BI_PEND
    ,MEDIAN(UMBI_ADJ_PENDING_CNT) AS MED_UMBI_PEND
    ,MEDIAN(ALL_ADJ_PENDING_CNT) AS MED_ALL_PEND
FROM
(SELECT XPEND.AS_OF_DT AS AS_OF_DATE 
                ,LAST_DAY(XPEND.AS_OF_DT) AS END_OF_MONTH
                ,LOSS_LOC_CD
                ,BASE_LOC_CD
                ,REC_SYS_ORIG_CD
                ,XPO_OWN_EMP_NR AS WORKER_PARTY_ID
                --,SUM(IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_PND_QTY, 0)) BI_PEND_QTY -- added for comparison
                --,SUM(IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_PND_QTY, 0)) UMBI_PEND_QTY -- added for comparison
                --,SUM(XPO_PND_QTY) ALL_PEND_QTY
                ,COUNT(DISTINCT IFF(EXPO.CLM_GRP_LEV_5_DC = 'BI', EXPO.LOSS_EXPOSURE_SK, NULL))
                    OVER (PARTITION BY XPEND.AS_OF_DT, EXPO.XPO_OWN_EMP_NR, LOSS_LOC_CD) AS BI_ADJ_PENDING_CNT
                ,COUNT(DISTINCT IFF(EXPO.CLM_GRP_LEV_5_DC = 'UMBI', EXPO.LOSS_EXPOSURE_SK, NULL))
                    OVER (PARTITION BY XPEND.AS_OF_DT, EXPO.XPO_OWN_EMP_NR, LOSS_LOC_CD) AS UMBI_ADJ_PENDING_CNT
                ,COUNT(distinct EXPO.LOSS_EXPOSURE_SK) OVER (PARTITION BY XPEND.AS_OF_DT, EXPO.XPO_OWN_EMP_NR, LOSS_LOC_CD) ALL_ADJ_PENDING_CNT -- ADDED LOCATION
        FROM PPNCCWH.CWH_CLAIMS.FC_LOSS_EXPOSURE_PEND_DAY XPEND
            INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE    EXPO ON XPEND.LOSS_EXPOSURE_VER_SK = EXPO.LOSS_EXPOSURE_VER_SK AND EXPO.xpo_del_rec_ind = 'N'
            INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS             LOSS ON EXPO.LOSS_VER_SK = LOSS.LOSS_VER_SK
            LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY       POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK  
        WHERE EXPO.FACT_EFFECTIVE_DT >= date(year(date(current_date()))-3 || '-01-01') 
        AND EXPO.XPO_STAT_DC <> 'VOID' -- REPLICATED FILTER FROM CURRENT_EXPO_CT CTE
        --AND PNC_LINE_OF_BUS_DC  = 'PERSONAL AUTO' -- REPLICATED FILTER FROM CURRENT_EXPO_CT CTE; REMOVED TO INCLUDE ALL PEND 

--GROUP BY 1,2,3,4,5
        QUALIFY ROW_NUMBER() OVER (PARTITION BY XPEND.AS_OF_DT, EXPO.XPO_OWN_EMP_NR, LOSS_LOC_CD ORDER BY EXPO.XPO_OWN_EMP_NR) = 1
) 

GROUP BY 1,2,3,4,5,6
        
 ) 

,PROP_PEND AS (SELECT LAST_DAY(AS_OF_DATE) AS AS_OF_DATE
        ,END_OF_MONTH
        ,LOSS_LOC_CD
        ,BASE_LOC_CD
        ,REC_SYS_ORIG_CD
        ,WORKER_PARTY_ID
        ,MEDIAN(PSECII_ADJ_PENDING_CNT) AS MED_PSECII_PEND
FROM
(SELECT XPEND.AS_OF_DT AS AS_OF_DATE 
                ,LAST_DAY(XPEND.AS_OF_DT) AS END_OF_MONTH
                ,LOSS_LOC_CD
                ,BASE_LOC_CD
                ,REC_SYS_ORIG_CD
                ,XPO_OWN_EMP_NR AS WORKER_PARTY_ID
                --,SUM(XPO_PND_QTY) PSECII_PEND_QTY --NEW 11/3
                ,COUNT(distinct EXPO.LOSS_EXPOSURE_SK) OVER (PARTITION BY XPEND.AS_OF_DT, EXPO.XPO_OWN_EMP_NR, LOSS_LOC_CD) PSECII_ADJ_PENDING_CNT -- ADDED LOCATION
        FROM PPNCCWH.CWH_CLAIMS.FC_LOSS_EXPOSURE_PEND_DAY XPEND
            INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_EXPOSURE" EXPO ON XPEND.LOSS_EXPOSURE_VER_SK = EXPO.LOSS_EXPOSURE_VER_SK AND EXPO.xpo_del_rec_ind = 'N'
            INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS"          LOSS ON XPEND.LOSS_VER_SK = LOSS.LOSS_VER_SK
            LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY          POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK  
        WHERE EXPO.FACT_EFFECTIVE_DT >= date(year(date(current_date()))-3 || '-01-01') 
        --AND XPEND.MONTH_END_IND = 'Y' -- tested on handful of adjusters; counts matched compared to query without month_end filter, but month end produced fewer lines
        AND LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') 
        AND XPO_INS_SPF_CNP_DC in('PERSONAL LIABILITY','LIABILITY')
--GROUP BY 1,2,3,4,5
        QUALIFY ROW_NUMBER() OVER (PARTITION BY XPEND.AS_OF_DT, EXPO.XPO_OWN_EMP_NR, LOSS_LOC_CD ORDER BY EXPO.XPO_OWN_EMP_NR) = 1
)
GROUP BY 1,2,3,4,5,6

) 
 
-- VALIDATED MONTHLY TOTALS BY ADJUSTER BY STATE AGAINST DAILY PENDING CODE --
-- want to calc the median rsv amount by month , by state, by worker --
-- 11/12: try leaving as_of_date as is (withont last_day) and run full code to compare row count (6 before enhancements, 147 with enhancements)
,RSV AS (SELECT LAST_DAY(AS_OF_DATE) AS AS_OF_DATE
    ,END_OF_MONTH
    ,LOSS_LOC_CD
    ,BASE_LOC_CD
    ,REC_SYS_ORIG_CD
    ,WORKER_PARTY_ID
    ,MEDIAN(BI_RSV_AMT) AS MED_BI_RSV
    ,MEDIAN(UMBI_RSV_AMT) AS MED_UMBI_RSV
    ,MEDIAN(ALL_RSV_AMT) AS MED_ALL_RSV  
FROM
(SELECT XPEND.AS_OF_DT AS AS_OF_DATE 
                ,LAST_DAY(XPEND.AS_OF_DT) AS END_OF_MONTH
                ,LOSS_LOC_CD
                ,BASE_LOC_CD
                ,REC_SYS_ORIG_CD
                ,XPO_OWN_EMP_NR AS WORKER_PARTY_ID
                ,SUM(IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_SPF_RSV_AMT, 0)) AS BI_RSV_AMT
                ,SUM(IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_SPF_RSV_AMT, 0)) AS UMBI_RSV_AMT
                ,SUM(XPO_SPF_RSV_AMT) ALL_RSV_AMT
        FROM PPNCCWH.CWH_CLAIMS.FC_LOSS_EXPOSURE_PEND_DAY XPEND
            INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE       EXPO ON XPEND.LOSS_EXPOSURE_VER_SK = EXPO.LOSS_EXPOSURE_VER_SK AND EXPO.xpo_del_rec_ind = 'N'
            INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS                LOSS ON EXPO.LOSS_VER_SK = LOSS.LOSS_VER_SK
            LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY          POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK 
        WHERE EXPO.FACT_EFFECTIVE_DT >= date(year(date(current_date()))-3 || '-01-01')   
        AND EXPO.XPO_STAT_DC <> 'VOID' -- REPLICATED FILTER FROM CURRENT_EXPO_CT CTE
        --AND PNC_LINE_OF_BUS_DC  = 'PERSONAL AUTO' -- REPLICATED FILTER FROM CURRENT_EXPO_CT CTE
        --AND XPEND.MONTH_END_IND = 'Y' -- FILTER APPLIED TO REDUCE ROW COUNT
          GROUP BY 1,2,3,4,5,6       
)

GROUP BY 1,2,3,4,5,6
) --select * from rsv WHERE WORKER_PARTY_ID = 'A0065' AND END_OF_MONTH = '2025-10-31';

,PROP_RSV AS (SELECT LAST_DAY(AS_OF_DATE) AS AS_OF_DATE
            ,END_OF_MONTH
            ,LOSS_LOC_CD
            ,BASE_LOC_CD
            ,REC_SYS_ORIG_CD
            ,WORKER_PARTY_ID
            ,MEDIAN(PSECII_RSV_AMT) AS MED_PSECII_RSV
FROM
(SELECT EXPO.FACT_EFFECTIVE_DT AS AS_OF_DATE
                ,LAST_DAY(EXPO.FACT_EFFECTIVE_DT) AS END_OF_MONTH
                ,LOSS_LOC_CD
                ,BASE_LOC_CD
                ,REC_SYS_ORIG_CD
                ,XPO_OWN_EMP_NR AS WORKER_PARTY_ID
                ,SUM(XPO_SPF_RSV_AMT) PSECII_RSV_AMT
            FROM PPNCCWH.CWH_CLAIMS.FC_LOSS_EXPOSURE_PEND_DAY XPEND
                INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE    EXPO ON XPEND.LOSS_EXPOSURE_VER_SK = EXPO.LOSS_EXPOSURE_VER_SK AND EXPO.xpo_del_rec_ind = 'N'
                INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS             LOSS ON EXPO.LOSS_VER_SK = LOSS.LOSS_VER_SK
                LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY       POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK 
            WHERE EXPO.FACT_EFFECTIVE_DT >= date(year(date(current_date()))-3 || '-01-01')   
            AND EXPO.XPO_STAT_DC <> 'VOID'
            AND LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') -- REPLICATED FILTER FROM PROP_PREP CTE
            AND XPO_INS_SPF_CNP_DC in('PERSONAL LIABILITY','LIABILITY') -- REPLICATED FILTER FROM PROP_PREP CTE
            --AND XPEND.MONTH_END_IND = 'Y' -- FILTER APPLIED TO REDUCE ROW COUNT
GROUP BY 1,2,3,4,5,6
) 
GROUP BY 1,2,3,4,5,6
)

,DISPO AS(SELECT EXPO.FACT_EFFECTIVE_DT AS AS_OF_DATE
                  ,LAST_DAY(EXPO.FACT_EFFECTIVE_DT) AS END_OF_MONTH
                  ,LOSS_LOC_CD
                  ,BASE_LOC_CD
                  ,REC_SYS_ORIG_CD
                  ,XPO_OWN_EMP_NR AS WORKER_PARTY_ID
                 ,SUM(IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_ORIGL_OPEN_QTY, 0)) AS BI_ORIGL_OPEN_QTY
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_ORIGL_OPEN_QTY, 0)) AS UMBI_ORIGL_OPEN_QTY
                  ,SUM(XPO_ORIGL_OPEN_QTY) ALL_ORIGL_OPEN_QTY
          
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_ORIGL_CLS_QTY, 0)) AS BI_ORIGL_CLS_QTY
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_ORIGL_CLS_QTY, 0)) AS UMBI_ORIGL_CLS_QTY
                  ,SUM(XPO_ORIGL_CLS_QTY) ALL_ORIGL_CLS_QTY
                  
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_REOP_QTY, 0)) AS BI_REOP_QTY
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_REOP_QTY, 0)) AS UMBI_REOP_QTY
                  ,SUM(XPO_REOP_QTY) ALL_REOP_QTY
          
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_RECL_QTY, 0)) AS BI_RECL_QTY
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_RECL_QTY, 0)) AS UMBI_RECL_QTY
                  ,SUM(XPO_RECL_QTY) ALL_RECL_QTY
          
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_DEL_QTY, 0)) AS BI_DEL_QTY
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_DEL_QTY, 0)) AS UMBI_DEL_QTY
                  ,SUM(XPO_DEL_QTY) ALL_DEL_QTY
          
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'BI', XPO_EMP_TRNF_QTY, 0)) BI_TRANSFER_IN_QTY        
                  ,SUM(IFF(CLM_GRP_LEV_5_DC = 'UMBI', XPO_EMP_TRNF_QTY, 0)) UMBI_TRANSFER_IN_QTY
                  ,SUM(XPO_EMP_TRNF_QTY) ALL_TRANSFER_IN_QTY
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPO
          INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS         LOSS ON EXPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
          LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY   POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK 
WHERE EXPO.FACT_EFFECTIVE_DT >= date(year(date(current_date()))-3 || '-01-01')      
          GROUP BY 1,2,3,4,5,6
)

,PROP_DISPO AS (SELECT 
                  EXPO.FACT_EFFECTIVE_DT AS AS_OF_DATE
                  ,LAST_DAY(EXPO.FACT_EFFECTIVE_DT) AS END_OF_MONTH
                  ,LOSS_LOC_CD
                  ,BASE_LOC_CD
                  ,REC_SYS_ORIG_CD
                  ,XPO_OWN_EMP_NR AS WORKER_PARTY_ID
                  ,SUM(XPO_ORIGL_OPEN_QTY) as EXP_OWNER_PSECII_ORG_OPEN_QTY
                  ,SUM(XPO_ORIGL_CLS_QTY) as EXP_OWNER_PSECII_ORG_CLOSE_QTY
                  ,SUM(XPO_REOP_QTY) as EXP_OWNER_PSECII_REOPEN_QTY
                  ,SUM(XPO_RECL_QTY)as EXP_OWNER_PSECII_RECLOSE_QTY
                  ,SUM(XPO_DEL_QTY) as EXP_OWNER_PSECII_DELETE_QTY
                  ,SUM(XPO_EMP_TRNF_QTY) as EXP_OWNER_PSECII_TRANSFER_IN_QTY


FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPO
          INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS         LOSS ON EXPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
          LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY   POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK 
WHERE EXPO.FACT_EFFECTIVE_DT >= date(year(date(current_date()))-3 || '-01-01')      
AND LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') 
AND XPO_INS_SPF_CNP_DC in('PERSONAL LIABILITY','LIABILITY')
GROUP BY 1,2,3,4,5,6
     ) 
  
,PROP_TRANSFER_OUT AS (SELECT EXPO.FACT_EFFECTIVE_DT AS AS_OF_DATE
                  ,LAST_DAY(EXPO.FACT_EFFECTIVE_DT) AS END_OF_MONTH
                  ,LOSS_LOC_CD
                  ,BASE_LOC_CD
                  ,REC_SYS_ORIG_CD
                  ,EXPO.XPO_PRV_OWNR_EMP_NR AS WORKER_PARTY_ID 
,SUM(XPO_EMP_TRNF_QTY) AS EXP_OWNER_PSECII_TRANSFER_OUT_QTY 
FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPO
                      INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON EXPO.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
                      LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY   POL  ON LOSS.LOSS_POLICY_VER_SK = POL.LOSS_POLICY_VER_SK 
WHERE EXPO.FACT_EFFECTIVE_DT >= date(year(date(current_date()))-3 || '-01-01')      
AND LOSS.PNC_LINE_OF_BUS_DC NOT IN ('PERSONAL AUTO','-') 
AND XPO_INS_SPF_CNP_DC in('PERSONAL LIABILITY','LIABILITY')
AND XPO_EMP_TRNF_QTY = 1
                  GROUP BY 1,2,3,4,5,6  
              ) 





,FINAL_ES1 AS(SELECT COALESCE (OPENS.AS_OF_DATE, OPEN_EXCL.AS_OF_DATE, OPEN_LAG15D.AS_OF_DATE, OPEN_LAG1MO.AS_OF_DATE, OPEN_LAG2MO.AS_OF_DATE, LTA.AS_OF_DATE, LTA_LAG.AS_OF_DATE, PROP_OPENS.AS_OF_DATE ,PROP_LTA.AS_OF_DATE, PROP_LTS.AS_OF_DATE, FIRST_OFFER.AS_OF_DATE, FIRST_OFFER_METRIC.AS_OF_DATE, LOST_TO_SUIT.AS_OF_DATE, INDEM.AS_OF_DATE, FCWP.AS_OF_DATE, PROP_FCWP.AS_OF_DATE, FNOL_LIAB.AS_OF_DATE, LIAB_OFFR.AS_OF_DATE, OFFR_STLMT.AS_OF_DATE, FRST_OFFR_AMT.AS_OF_DATE, FIRST_SETTLE_AMT.AS_OF_DATE, FIRST_SETTLE_COUNT.AS_OF_DATE, OFFER_METRICS.AS_OF_DATE, DAY30_STATUS.AS_OF_DATE, TRANSFER_OUT.AS_OF_DATE, DISPO.AS_OF_DATE, PROP_DISPO.AS_OF_DATE, PROP_TRANSFER_OUT.AS_OF_DATE, PEND_E.AS_OF_DATE, PROP_PEND.AS_OF_DATE, RSV.AS_OF_DATE, PROP_RSV.AS_OF_DATE) AS AS_OF_DATE

          ,COALESCE (OPENS.END_OF_MONTH, OPEN_EXCL.END_OF_MONTH, OPEN_LAG15D.END_OF_MONTH, OPEN_LAG1MO.END_OF_MONTH, OPEN_LAG2MO.END_OF_MONTH, LTA.END_OF_MONTH, LTA_LAG.END_OF_MONTH, PROP_OPENS.END_OF_MONTH ,PROP_LTA.END_OF_MONTH, PROP_LTS.END_OF_MONTH, FIRST_OFFER.END_OF_MONTH, FIRST_OFFER_METRIC.END_OF_MONTH, LOST_TO_SUIT.END_OF_MONTH, INDEM.END_OF_MONTH, FCWP.END_OF_MONTH, PROP_FCWP.END_OF_MONTH, FNOL_LIAB.END_OF_MONTH, LIAB_OFFR.END_OF_MONTH, OFFR_STLMT.END_OF_MONTH, FRST_OFFR_AMT.END_OF_MONTH,FIRST_SETTLE_AMT.END_OF_MONTH, FIRST_SETTLE_COUNT.END_OF_MONTH, OFFER_METRICS.END_OF_MONTH, DAY30_STATUS.END_OF_MONTH, TRANSFER_OUT.END_OF_MONTH, DISPO.END_OF_MONTH, PROP_DISPO.END_OF_MONTH, PROP_TRANSFER_OUT.END_OF_MONTH, PEND_E.END_OF_MONTH, PROP_PEND.END_OF_MONTH, RSV.END_OF_MONTH, PROP_RSV.END_OF_MONTH) AS END_OF_MONTH
          
          ,COALESCE (OPENS.LOSS_LOC_CD, OPEN_EXCL.LOSS_LOC_CD, OPEN_LAG15D.LOSS_LOC_CD, OPEN_LAG1MO.LOSS_LOC_CD, OPEN_LAG2MO.LOSS_LOC_CD, LTA.LOSS_LOC_CD, LTA_LAG.LOSS_LOC_CD, PROP_OPENS.LOSS_LOC_CD ,PROP_LTA.LOSS_LOC_CD, PROP_LTS.LOSS_LOC_CD, FIRST_OFFER.LOSS_LOC_CD, FIRST_OFFER_METRIC.LOSS_LOC_CD, LOST_TO_SUIT.LOSS_LOC_CD, INDEM.LOSS_LOC_CD, FCWP.LOSS_LOC_CD, PROP_FCWP.LOSS_LOC_CD, FNOL_LIAB.LOSS_LOC_CD, LIAB_OFFR.LOSS_LOC_CD, OFFR_STLMT.LOSS_LOC_CD, FRST_OFFR_AMT.LOSS_LOC_CD, FIRST_SETTLE_AMT.LOSS_LOC_CD, FIRST_SETTLE_COUNT.LOSS_LOC_CD, OFFER_METRICS.LOSS_LOC_CD, DAY30_STATUS.LOSS_LOC_CD, TRANSFER_OUT.LOSS_LOC_CD, DISPO.LOSS_LOC_CD, PROP_DISPO.LOSS_LOC_CD, PROP_TRANSFER_OUT.LOSS_LOC_CD, PEND_E.LOSS_LOC_CD, PROP_PEND.LOSS_LOC_CD, RSV.LOSS_LOC_CD, PROP_RSV.LOSS_LOC_CD) AS LOSS_LOC_CD

          ,COALESCE (OPENS.BASE_LOC_CD, OPEN_EXCL.BASE_LOC_CD, OPEN_LAG15D.BASE_LOC_CD, OPEN_LAG1MO.BASE_LOC_CD, OPEN_LAG2MO.BASE_LOC_CD, LTA.BASE_LOC_CD, LTA_LAG.BASE_LOC_CD, PROP_OPENS.BASE_LOC_CD ,PROP_LTA.BASE_LOC_CD, PROP_LTS.BASE_LOC_CD, FIRST_OFFER.BASE_LOC_CD, FIRST_OFFER_METRIC.BASE_LOC_CD, LOST_TO_SUIT.BASE_LOC_CD, INDEM.BASE_LOC_CD, FCWP.BASE_LOC_CD, PROP_FCWP.BASE_LOC_CD, FNOL_LIAB.BASE_LOC_CD, LIAB_OFFR.BASE_LOC_CD, OFFR_STLMT.BASE_LOC_CD, FRST_OFFR_AMT.BASE_LOC_CD, FIRST_SETTLE_AMT.BASE_LOC_CD, FIRST_SETTLE_COUNT.BASE_LOC_CD, OFFER_METRICS.BASE_LOC_CD, DAY30_STATUS.BASE_LOC_CD, TRANSFER_OUT.BASE_LOC_CD, DISPO.BASE_LOC_CD, PROP_DISPO.BASE_LOC_CD, PROP_TRANSFER_OUT.BASE_LOC_CD, PEND_E.BASE_LOC_CD, PROP_PEND.BASE_LOC_CD, RSV.BASE_LOC_CD, PROP_RSV.BASE_LOC_CD) AS BASE_LOC_CD
          
          ,COALESCE (OPENS.REC_SYS_ORIG_CD, OPEN_EXCL.REC_SYS_ORIG_CD, OPEN_LAG15D.REC_SYS_ORIG_CD, OPEN_LAG1MO.REC_SYS_ORIG_CD, OPEN_LAG2MO.REC_SYS_ORIG_CD, LTA.REC_SYS_ORIG_CD, LTA_LAG.REC_SYS_ORIG_CD, PROP_OPENS.REC_SYS_ORIG_CD ,PROP_LTA.REC_SYS_ORIG_CD, PROP_LTS.REC_SYS_ORIG_CD, FIRST_OFFER.REC_SYS_ORIG_CD, FIRST_OFFER_METRIC.REC_SYS_ORIG_CD, LOST_TO_SUIT.REC_SYS_ORIG_CD, INDEM.REC_SYS_ORIG_CD, FCWP.REC_SYS_ORIG_CD, PROP_FCWP.REC_SYS_ORIG_CD, FNOL_LIAB.REC_SYS_ORIG_CD, LIAB_OFFR.REC_SYS_ORIG_CD, OFFR_STLMT.REC_SYS_ORIG_CD, FRST_OFFR_AMT.REC_SYS_ORIG_CD, FIRST_SETTLE_AMT.REC_SYS_ORIG_CD, FIRST_SETTLE_COUNT.REC_SYS_ORIG_CD, OFFER_METRICS.REC_SYS_ORIG_CD, DAY30_STATUS.REC_SYS_ORIG_CD, TRANSFER_OUT.REC_SYS_ORIG_CD, DISPO.REC_SYS_ORIG_CD, PROP_DISPO.REC_SYS_ORIG_CD, PROP_TRANSFER_OUT.REC_SYS_ORIG_CD, PEND_E.REC_SYS_ORIG_CD, PROP_PEND.REC_SYS_ORIG_CD, RSV.REC_SYS_ORIG_CD, PROP_RSV.REC_SYS_ORIG_CD) AS REC_SYS_ORIG_CD
          
          ,COALESCE (OPENS.WORKER_PARTY_ID, OPEN_EXCL.WORKER_PARTY_ID, OPEN_LAG15D.WORKER_PARTY_ID, OPEN_LAG1MO.WORKER_PARTY_ID, OPEN_LAG2MO.WORKER_PARTY_ID, LTA.WORKER_PARTY_ID, LTA_LAG.WORKER_PARTY_ID, PROP_OPENS.WORKER_PARTY_ID ,PROP_LTA.WORKER_PARTY_ID, PROP_LTS.WORKER_PARTY_ID, FIRST_OFFER.WORKER_PARTY_ID, FIRST_OFFER_METRIC.WORKER_PARTY_ID, LOST_TO_SUIT.WORKER_PARTY_ID, INDEM.WORKER_PARTY_ID, FCWP.WORKER_PARTY_ID, PROP_FCWP.WORKER_PARTY_ID, FNOL_LIAB.WORKER_PARTY_ID, LIAB_OFFR.WORKER_PARTY_ID, OFFR_STLMT.WORKER_PARTY_ID, FRST_OFFR_AMT.WORKER_PARTY_ID, FIRST_SETTLE_AMT.WORKER_PARTY_ID, FIRST_SETTLE_COUNT.WORKER_PARTY_ID, OFFER_METRICS.WORKER_PARTY_ID, DAY30_STATUS.WORKER_PARTY_ID, TRANSFER_OUT.WORKER_PARTY_ID, DISPO.WORKER_PARTY_ID, PROP_DISPO.WORKER_PARTY_ID, PROP_TRANSFER_OUT.WORKER_PARTY_ID, PEND_E.WORKER_PARTY_ID, PROP_PEND.WORKER_PARTY_ID, RSV.WORKER_PARTY_ID, PROP_RSV.WORKER_PARTY_ID) AS WORKER_PARTY_ID
        

,NVL(TOTAL_BI_XPO_ORIGL_OPEN_QTY, 0) TOTAL_BI_ORIG_OPEN_QTY
,NVL(TOTAL_UMBI_XPO_ORIGL_OPEN_QTY, 0) TOTAL_UM_ORIG_OPEN_QTY
,NVL(BI_XPO_ORIGL_OPEN_QTY, 0) BI_ORIG_OPEN_QTY
,NVL(UMBI_XPO_ORIGL_OPEN_QTY, 0) UM_ORIG_OPEN_QTY
,NVL(BI_XPO_ORIGL_OPEN_QTY_15DLAG, 0) BI_ORIG_OPEN_QTY_15DLAG
,NVL(BI_XPO_ORIGL_OPEN_QTY_1MOLAG, 0) BI_ORIG_OPEN_QTY_1MOLAG
,NVL(UMBI_XPO_ORIGL_OPEN_QTY_1MOLAG, 0) UM_ORIG_OPEN_QTY_1MOLAG
,NVL(UMBI_XPO_ORIGL_OPEN_QTY_2MOLAG, 0) UM_ORIG_OPEN_QTY_2MOLAG
,NVL(BI_XPO_ORIGL_OPEN_QTY_2MOLAG, 0) BI_ORIG_OPEN_QTY_2MOLAG
,NVL(BI_LOST_TO_ATTY_QTY, 0) BILostToAtty
,NVL(UMBI_LOST_TO_ATTY_QTY, 0) UMBILostToAtty
,NVL(BI_LOST_TO_ATTY_QTY_1MOLAG, 0) BILostToAtty1MoLag
,NVL(UMBI_LOST_TO_ATTY_QTY_1MOLAG, 0) UMBILostToAtty1MoLag
,NVL(PSECII_LOST_TO_ATTY_QTY, 0) PSECII_LOST_TO_ATTY_QTY
,NVL(PSECII_XPO_ORIGL_OPEN_QTY, 0) PSECII_XPO_ORIGL_OPEN_QTY
,NVL(PSECII_LOSTTOSUIT_QTY, 0) PSECII_LOSTTOSUIT_QTY
,0 AS BI_ES15day_QTY
,0 AS UM_ES30day_QTY
,0 AS UM_ES60day_QTY
,0 AS BI_ES30to60day_QTY
,0 AS BI_ES15to30day_QTY
,0 AS BI_ES15day_COUNTS_ONLY
,0 AS BI_ES15to30day_COUNTS_ONLY
,0 AS BI_ES30to60day_COUNTS_ONLY
,0 AS UM_ES30day_COUNTS_ONLY
,0 AS BI_ES15day_CWOP_COUNTS_ONLY
,0 AS BI_ES15to30day_CWOP_COUNTS_ONLY
,0 AS BI_ES30to60day_CWOP_COUNTS_ONLY
,0 AS UM_ES30day_CWOP_COUNTS_ONLY
,0 AS BI_ES_QTY_15DLAG
--,0 AS UM_ES_QTY_30DLAG
,0 AS BI_ES15Day_QTY_1MOLAG
,0 AS BI_ES15to30_QTY_1MOLAG
,0 AS UM_ES30Day_QTY_1MOLAG
,0 AS UM_ES60Day_QTY_2MOLAG
,0 AS BI_ES30to60_QTY_2MOLAG
,0 AS BI_ES15to30_QTY_2MOLAG
,0 AS BI_ES15Day_QTY_2MOLAG
,NVL(BI_OPN_TO_INJOFR_2D_QTY, 0) BI_OPN_TO_INJOFR_2D_QTY
,NVL(UMBI_OPN_TO_INJOFR_30D_QTY, 0) UMBI_OPN_TO_INJOFR_30D_QTY
,NVL(BI_FIRST_OFFER_COUNT, 0) BI_FIRST_OFFER_COUNT
,NVL(BI_LOSTTOSUIT_QTY, 0) BI_LOSTTOSUIT_QTY
,NVL(UMBI_LOSTTOSUIT_QTY, 0) UMBI_LOSTTOSUIT_QTY
,NVL(UIM_NET_INDEMNITY, 0) UIM_NET_INDEMNITY
,NVL(UM_NET_INDEMNITY, 0) UM_NET_INDEMNITY
,NVL(UMBI_NET_INDEMNITY, 0) UMBI_NET_INDEMNITY
,NVL(BI_NET_INDEMNITY, 0) BI_NET_INDEMNITY
,NVL(BI_FCWPin15Days_NET_INDEMNITY, 0) BI_FCWPin15Days_NET_INDEMNITY
,NVL(UMBI_FCWPin30Days_NET_INDEMNITY, 0) UMBI_FCWPin30Days_NET_INDEMNITY
,NVL(RSV.MED_BI_RSV, 0) MED_BI_RSV
,NVL(RSV.MED_UMBI_RSV, 0) MED_UMBI_RSV
,NVL(PROP_RSV.MED_PSECII_RSV, 0) MED_PSECII_RSV
,NVL(RSV.MED_ALL_RSV, 0) MED_ALL_RSV
,NVL(BI_FCWPin15Days_QTY, 0) BI_FCWPin15Days_QTY
,NVL(UMBI_FCWPin30Days_QTY, 0) UMBI_FCWPin30Days_QTY
,NVL(BI_FCWP_QTY, 0) BI_FCWP_QTY
,NVL(UMBI_FCWP_QTY, 0) UMBI_FCWP_QTY
,NVL(UIM_FCWP_QTY, 0) UIM_FCWP_QTY
,NVL(UM_FCWP_QTY, 0) UM_FCWP_QTY
,NVL(PSECII_FCWP_QTY, 0) PSECII_FCWP_QTY
,NVL(FNOL_ORIG_LIAB_7DAYS_BI_QTY, 0) PCH_FNOL_ORIG_LIAB_DET_7D_QTY
,NVL(FNOL_ORIG_LIAB_BI_QTY, 0) PCH_FNOL_TO_ORIG_LIAB_DET_QTY
,NVL(LIAB_FRST_OFFR_2DAYS_BI_QTY, 0) EXP_OWNER_LIAB_FRST_OFFR_2D_BI_QTY   
,NVL(LIAB_FRST_OFFR_BI_QTY, 0) EXP_OWNER_LIAB_FRST_OFFR_BI_QTY
,NVL(FRST_OFFR_TO_SETTLE_7DAYS_BI_QTY, 0) ACT_AGT_FRST_OFFR_SETTLE_7D_BI_QTY   
,NVL(FRST_OFFR_TO_SETTLE_BI_QTY, 0) ACT_AGT_LIAB_FRST_OFFR_BI_QTY
,NVL(BI_FRST_OFFR_TOTAL_INDEM, 0) ACT_AGT_BI_FRST_OFFR_TOTAL_AMT 
,NVL(BI_FIRST_SETTLE_AMT, 0) ACT_AGT_BI_FIRST_SETTLE_AMT 
,NVL(BI_SETTLE_COUNT, 0) ACT_AGT_BI_FIRST_SETTLE_COUNT 
,NVL(OFFER_CYC_TM_DAYS, 0) ACT_AGT_BI_OFFER_CT_DAYS  
,NVL(OFFER_CYC_TM_COUNTS, 0) ACT_AGT_BI_OFFER_CT_CNT 
,NVL(NEW_OFFER_COUNT, 0) ACT_AGT_BI_OFFER_COUNT
,NVL(DAY_30_ATTY_BEFORE_OPEN_CNT, 0) DAY30_ATTY_BEFORE_OPEN_CNT
,NVL(DAY_30_EARLY_SETTLE_CNT, 0) DAY30_EARLY_SETTLE_CNT
,NVL(DAY_30_LOST_TO_ATTY_CNT, 0) DAY30_LOST_TO_ATTY_CNT
,NVL(DAY_30_CWOP_CNT, 0) DAY30_CWOP_CNT
,NVL(DAY_30_OPEN_PEND_CNT, 0) DAY30_OPEN_PEND_CNT
,NVL(UMBI_TRANSFER_OUT_QTY, 0) EXP_OWNER_UMBI_TRANSFER_OUT_QTY 
,NVL(BI_TRANSFER_OUT_QTY, 0) EXP_OWNER_BI_TRANSFER_OUT_QTY
,NVL(ALL_TRANSFER_OUT_QTY, 0) EXP_OWNER_ALL_TRANSFER_OUT_QTY
,NVL(BI_ORIGL_OPEN_QTY, 0) EXP_OWNER_BI_ORG_OPEN_QTY
,NVL(UMBI_ORIGL_OPEN_QTY, 0) EXP_OWNER_UMBI_ORG_OPEN_QTY
,NVL(ALL_ORIGL_OPEN_QTY, 0) EXP_OWNER_ALL_ORG_OPEN_QTY
,NVL(BI_ORIGL_CLS_QTY, 0) EXP_OWNER_BI_ORG_CLOSE_QTY
,NVL(UMBI_ORIGL_CLS_QTY, 0) EXP_OWNER_UMBI_ORG_CLOSE_QTY
,NVL(ALL_ORIGL_CLS_QTY, 0) EXP_OWNER_ALL_ORG_CLOSE_QTY
,NVL(BI_REOP_QTY, 0) EXP_OWNER_BI_REOPEN_QTY
,NVL(UMBI_REOP_QTY, 0) EXP_OWNER_UMBI_REOPEN_QTY
,NVL(ALL_REOP_QTY, 0) EXP_OWNER_ALL_REOPEN_QTY
,NVL(BI_RECL_QTY, 0) EXP_OWNER_BI_RECLOSE_QTY
,NVL(UMBI_RECL_QTY, 0) EXP_OWNER_UMBI_RECLOSE_QTY
,NVL(ALL_RECL_QTY, 0) EXP_OWNER_ALL_RECLOSE_QTY
,NVL(BI_DEL_QTY, 0) EXP_OWNER_BI_DELETE_QTY
,NVL(UMBI_DEL_QTY, 0) EXP_OWNER_UMBI_DELETE_QTY
,NVL(ALL_DEL_QTY, 0) EXP_OWNER_ALL_DELETE_QTY
,NVL(BI_TRANSFER_IN_QTY, 0) EXP_OWNER_BI_TRANSFER_IN_QTY 
,NVL(UMBI_TRANSFER_IN_QTY, 0) EXP_OWNER_UMBI_TRANSFER_IN_QTY
,NVL(ALL_TRANSFER_IN_QTY, 0) EXP_OWNER_ALL_TRANSFER_IN_QTY  
,NVL(EXP_OWNER_PSECII_ORG_OPEN_QTY, 0) EXP_OWNER_PSECII_ORG_OPEN_QTY
,NVL(EXP_OWNER_PSECII_ORG_CLOSE_QTY, 0) EXP_OWNER_PSECII_ORG_CLOSE_QTY
,NVL(EXP_OWNER_PSECII_REOPEN_QTY, 0) EXP_OWNER_PSECII_REOPEN_QTY
,NVL(EXP_OWNER_PSECII_RECLOSE_QTY, 0) EXP_OWNER_PSECII_RECLOSE_QTY
,NVL(EXP_OWNER_PSECII_DELETE_QTY, 0) EXP_OWNER_PSECII_DELETE_QTY
,NVL(EXP_OWNER_PSECII_TRANSFER_IN_QTY, 0) EXP_OWNER_PSECII_TRANSFER_IN_QTY
,NVL(EXP_OWNER_PSECII_TRANSFER_OUT_QTY, 0) EXP_OWNER_PSECII_TRANSFER_OUT_QTY
,NVL(PEND_E.MED_BI_PEND,0) MED_BI_PEND-- MEDIAN FIELDS
,NVL(PEND_E.MED_UMBI_PEND,0) MED_UMBI_PEND-- MEDIAN FIELDS
,NVL(PROP_PEND.MED_PSECII_PEND,0) MED_PSECII_PEND--MEDIAN FIELDS
,NVL(PEND_E.MED_ALL_PEND,0) MED_ALL_PEND-- MEDIAN FIELDS




FROM OPENS 

FULL JOIN OPEN_EXCL ON OPENS.AS_OF_DATE = OPEN_EXCL.AS_OF_DATE 
AND OPENS.END_OF_MONTH = OPEN_EXCL.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = OPEN_EXCL.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = OPEN_EXCL.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = OPEN_EXCL.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = OPEN_EXCL.WORKER_PARTY_ID

FULL JOIN OPEN_LAG15D ON OPENS.AS_OF_DATE = OPEN_LAG15D.AS_OF_DATE 
AND OPENS.END_OF_MONTH = OPEN_LAG15D.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = OPEN_LAG15D.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = OPEN_LAG15D.BASE_LOC_CD
AND OPENS.REC_SYS_ORIG_CD = OPEN_LAG15D.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = OPEN_LAG15D.WORKER_PARTY_ID

FULL JOIN OPEN_LAG1MO ON OPENS.AS_OF_DATE = OPEN_LAG1MO.AS_OF_DATE 
AND OPENS.END_OF_MONTH = OPEN_LAG1MO.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = OPEN_LAG1MO.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = OPEN_LAG1MO.BASE_LOC_CD
AND OPENS.REC_SYS_ORIG_CD = OPEN_LAG1MO.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = OPEN_LAG1MO.WORKER_PARTY_ID

FULL JOIN OPEN_LAG2MO ON OPENS.AS_OF_DATE = OPEN_LAG2MO.AS_OF_DATE 
AND OPENS.END_OF_MONTH = OPEN_LAG2MO.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = OPEN_LAG2MO.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = OPEN_LAG2MO.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = OPEN_LAG2MO.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = OPEN_LAG2MO.WORKER_PARTY_ID

FULL JOIN LTA ON OPENS.AS_OF_DATE = LTA.AS_OF_DATE 
AND OPENS.END_OF_MONTH = LTA.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = LTA.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = LTA.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = LTA.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = LTA.WORKER_PARTY_ID

FULL JOIN LTA_LAG ON OPENS.AS_OF_DATE = LTA_LAG.AS_OF_DATE 
AND OPENS.END_OF_MONTH = LTA_LAG.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = LTA_LAG.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = LTA_LAG.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = LTA_LAG.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = LTA_LAG.WORKER_PARTY_ID

FULL JOIN PROP_OPENS ON OPENS.AS_OF_DATE = PROP_OPENS.AS_OF_DATE 
AND OPENS.END_OF_MONTH = PROP_OPENS.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = PROP_OPENS.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = PROP_OPENS.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = PROP_OPENS.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = PROP_OPENS.WORKER_PARTY_ID

FULL JOIN PROP_LTA ON OPENS.AS_OF_DATE = PROP_LTA.AS_OF_DATE 
AND OPENS.END_OF_MONTH = PROP_LTA.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = PROP_LTA.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = PROP_LTA.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = PROP_LTA.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = PROP_LTA.WORKER_PARTY_ID

FULL JOIN PROP_LTS ON OPENS.AS_OF_DATE = PROP_LTS.AS_OF_DATE 
AND OPENS.END_OF_MONTH = PROP_LTS.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = PROP_LTS.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = PROP_LTS.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = PROP_LTS.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = PROP_LTS.WORKER_PARTY_ID

FULL JOIN FIRST_OFFER_METRIC ON OPENS.AS_OF_DATE = FIRST_OFFER_METRIC.AS_OF_DATE 
AND OPENS.END_OF_MONTH = FIRST_OFFER_METRIC.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = FIRST_OFFER_METRIC.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = FIRST_OFFER_METRIC.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = FIRST_OFFER_METRIC.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = FIRST_OFFER_METRIC.WORKER_PARTY_ID
          
FULL JOIN FIRST_OFFER ON OPENS.AS_OF_DATE = FIRST_OFFER.AS_OF_DATE 
AND OPENS.END_OF_MONTH = FIRST_OFFER.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = FIRST_OFFER.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = FIRST_OFFER.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = FIRST_OFFER.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = FIRST_OFFER.WORKER_PARTY_ID
   
FULL JOIN LOST_TO_SUIT ON OPENS.AS_OF_DATE = LOST_TO_SUIT.AS_OF_DATE 
AND OPENS.END_OF_MONTH = LOST_TO_SUIT.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = LOST_TO_SUIT.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = LOST_TO_SUIT.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = LOST_TO_SUIT.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = LOST_TO_SUIT.WORKER_PARTY_ID
          
          
FULL JOIN INDEM ON OPENS.AS_OF_DATE = INDEM.AS_OF_DATE 
AND OPENS.END_OF_MONTH = INDEM.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = INDEM.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = INDEM.BASE_LOC_CD
AND OPENS.REC_SYS_ORIG_CD = INDEM.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = INDEM.WORKER_PARTY_ID 
          

FULL JOIN FCWP ON OPENS.AS_OF_DATE = FCWP.AS_OF_DATE 
AND OPENS.END_OF_MONTH = FCWP.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = FCWP.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = FCWP.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = FCWP.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = FCWP.WORKER_PARTY_ID 

FULL JOIN PROP_FCWP ON OPENS.AS_OF_DATE = PROP_FCWP.AS_OF_DATE 
AND OPENS.END_OF_MONTH = PROP_FCWP.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = PROP_FCWP.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = PROP_FCWP.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = PROP_FCWP.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = PROP_FCWP.WORKER_PARTY_ID 

FULL JOIN FNOL_LIAB ON OPENS.AS_OF_DATE = FNOL_LIAB.AS_OF_DATE 
AND OPENS.END_OF_MONTH = FNOL_LIAB.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = FNOL_LIAB.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = FNOL_LIAB.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = FNOL_LIAB.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = FNOL_LIAB.WORKER_PARTY_ID 
         
FULL JOIN LIAB_OFFR ON OPENS.AS_OF_DATE = LIAB_OFFR.AS_OF_DATE 
AND OPENS.END_OF_MONTH = LIAB_OFFR.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = LIAB_OFFR.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = LIAB_OFFR.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = LIAB_OFFR.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = LIAB_OFFR.WORKER_PARTY_ID 

FULL JOIN OFFR_STLMT ON OPENS.AS_OF_DATE = OFFR_STLMT.AS_OF_DATE 
AND OPENS.END_OF_MONTH = OFFR_STLMT.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = OFFR_STLMT.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = OFFR_STLMT.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = OFFR_STLMT.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = OFFR_STLMT.WORKER_PARTY_ID 

FULL JOIN FRST_OFFR_AMT ON OPENS.AS_OF_DATE = FRST_OFFR_AMT.AS_OF_DATE 
AND OPENS.END_OF_MONTH = FRST_OFFR_AMT.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = FRST_OFFR_AMT.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = FRST_OFFR_AMT.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = FRST_OFFR_AMT.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = FRST_OFFR_AMT.WORKER_PARTY_ID 

FULL JOIN FIRST_SETTLE_AMT ON OPENS.AS_OF_DATE = FIRST_SETTLE_AMT.AS_OF_DATE 
AND OPENS.END_OF_MONTH = FIRST_SETTLE_AMT.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = FIRST_SETTLE_AMT.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = FIRST_SETTLE_AMT.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = FIRST_SETTLE_AMT.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = FIRST_SETTLE_AMT.WORKER_PARTY_ID 

FULL JOIN FIRST_SETTLE_COUNT ON OPENS.AS_OF_DATE = FIRST_SETTLE_COUNT.AS_OF_DATE 
AND OPENS.END_OF_MONTH = FIRST_SETTLE_COUNT.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = FIRST_SETTLE_COUNT.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = FIRST_SETTLE_COUNT.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = FIRST_SETTLE_COUNT.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = FIRST_SETTLE_COUNT.WORKER_PARTY_ID 

FULL JOIN OFFER_METRICS ON OPENS.AS_OF_DATE = OFFER_METRICS.AS_OF_DATE 
AND OPENS.END_OF_MONTH = OFFER_METRICS.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = OFFER_METRICS.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = OFFER_METRICS.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = OFFER_METRICS.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = OFFER_METRICS.WORKER_PARTY_ID 

FULL JOIN DAY30_STATUS ON OPENS.AS_OF_DATE = DAY30_STATUS.AS_OF_DATE 
AND OPENS.END_OF_MONTH = DAY30_STATUS.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = DAY30_STATUS.LOSS_LOC_CD
AND OPENS.BASE_LOC_CD = DAY30_STATUS.BASE_LOC_CD
AND OPENS.REC_SYS_ORIG_CD = DAY30_STATUS.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = DAY30_STATUS.WORKER_PARTY_ID 

FULL JOIN TRANSFER_OUT ON OPENS.AS_OF_DATE = TRANSFER_OUT.AS_OF_DATE 
AND OPENS.END_OF_MONTH = TRANSFER_OUT.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = TRANSFER_OUT.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = TRANSFER_OUT.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = TRANSFER_OUT.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = TRANSFER_OUT.WORKER_PARTY_ID
                              
FULL JOIN DISPO ON OPENS.AS_OF_DATE = DISPO.AS_OF_DATE 
AND OPENS.END_OF_MONTH = DISPO.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = DISPO.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = DISPO.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = DISPO.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = DISPO.WORKER_PARTY_ID 

FULL JOIN PROP_DISPO ON OPENS.AS_OF_DATE = PROP_DISPO.AS_OF_DATE 
AND OPENS.END_OF_MONTH = PROP_DISPO.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = PROP_DISPO.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = PROP_DISPO.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = PROP_DISPO.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = PROP_DISPO.WORKER_PARTY_ID 

FULL JOIN PROP_TRANSFER_OUT ON OPENS.AS_OF_DATE = PROP_TRANSFER_OUT.AS_OF_DATE 
AND OPENS.END_OF_MONTH = PROP_TRANSFER_OUT.END_OF_MONTH 
AND OPENS.LOSS_LOC_CD = PROP_TRANSFER_OUT.LOSS_LOC_CD 
AND OPENS.BASE_LOC_CD = PROP_TRANSFER_OUT.BASE_LOC_CD 
AND OPENS.REC_SYS_ORIG_CD = PROP_TRANSFER_OUT.REC_SYS_ORIG_CD 
AND OPENS.WORKER_PARTY_ID = PROP_TRANSFER_OUT.WORKER_PARTY_ID 

FULL JOIN PEND_E ON OPENS.AS_OF_DATE = PEND_E.AS_OF_DATE
AND  OPENS.END_OF_MONTH = PEND_E.END_OF_MONTH
AND OPENS.LOSS_LOC_CD = PEND_E.LOSS_LOC_CD
AND OPENS.BASE_LOC_CD = PEND_E.BASE_LOC_CD
AND OPENS.REC_SYS_ORIG_CD = PEND_E.REC_SYS_ORIG_CD
AND OPENS.WORKER_PARTY_ID = PEND_E.WORKER_PARTY_ID

FULL JOIN PROP_PEND ON OPENS.AS_OF_DATE = PROP_PEND.AS_OF_DATE
AND OPENS.END_OF_MONTH = PROP_PEND.END_OF_MONTH
AND OPENS.LOSS_LOC_CD = PROP_PEND.LOSS_LOC_CD
AND OPENS.BASE_LOC_CD = PROP_PEND.BASE_LOC_CD
AND OPENS.REC_SYS_ORIG_CD = PROP_PEND.REC_SYS_ORIG_CD
AND OPENS.WORKER_PARTY_ID = PROP_PEND.WORKER_PARTY_ID

FULL JOIN RSV ON OPENS.AS_OF_DATE = RSV.AS_OF_DATE
AND OPENS.END_OF_MONTH = RSV.END_OF_MONTH
AND OPENS.LOSS_LOC_CD = RSV.LOSS_LOC_CD
AND OPENS.BASE_LOC_CD = RSV.BASE_LOC_CD
AND OPENS.REC_SYS_ORIG_CD = RSV.REC_SYS_ORIG_CD
AND OPENS.WORKER_PARTY_ID = RSV.WORKER_PARTY_ID

FULL JOIN PROP_RSV ON OPENS.AS_OF_DATE = PROP_RSV.AS_OF_DATE
AND OPENS.END_OF_MONTH = PROP_RSV.END_OF_MONTH
AND OPENS.LOSS_LOC_CD = PROP_RSV.LOSS_LOC_CD
AND OPENS.BASE_LOC_CD = PROP_RSV.BASE_LOC_CD
AND OPENS.REC_SYS_ORIG_CD = PROP_RSV.REC_SYS_ORIG_CD
AND OPENS.WORKER_PARTY_ID = PROP_RSV.WORKER_PARTY_ID

) 


,METRICS AS (SELECT FINAL_ES1.*

,week_end_dt
,ACTIVE_WORKER.INDIV_FULL_NM as ACTIVE_INDIV_FULL_NM
,ACTIVE_WORKER.MANAGER_LEVEL_NM as ACTIVE_MANAGER_LEVEL_NM
,ACTIVE_WORKER.DIRECTOR_LEVEL_NM as ACTaIVE_DIRECTOR_LEVEL_NM
,ACTIVE_WORKER.EXEC_DIRECTOR_LEVEL_NM as ACTIVE_EXEC_DIRECTOR_LEVEL_NM
,ACTIVE_WORKER.AVP_LEVEL_NM as ACTIVE_AVP_LEVEL_NM
,ACTIVE_WORKER.REPORT_LEVEL_3_NM AS ACTIVE_EMG_1 
,ACTIVE_WORKER.REPORT_LEVEL_4_NM AS ACTIVE_EMG_2
,ACTIVE_WORKER.JOB_TITLE_DC as ACTIVE_JOB_CLASS_DESC
,HISTORICAL_WORKER.INDIV_FULL_NM AS HISTORICAL_INDIV_FULL_NM
,HISTORICAL_WORKER.MANAGER_LEVEL_NM AS HISTORICAL_MANAGER_LEVEL_NM
,HISTORICAL_WORKER.DIRECTOR_LEVEL_NM AS HISTORICAL_DIRECTOR_LEVEL_NM 
,HISTORICAL_WORKER.EXEC_DIRECTOR_LEVEL_NM as HISTORICAL_EXEC_DIRECTOR_LEVEL_NM
,HISTORICAL_WORKER.AVP_LEVEL_NM as HISTORICAL_AVP_LEVEL_NM
,HISTORICAL_WORKER.REPORT_LEVEL_3_NM AS HISTORICAL_EMG_1 
,HISTORICAL_WORKER.REPORT_LEVEL_4_NM AS HISTORICAL_EMG_2
,HISTORICAL_WORKER.JOB_TITLE_DC as HISTORICAL_JOB_CLASS_DESC
FROM FINAL_ES1
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" HISTORICAL_WORKER ON RIGHT(UPPER(FINAL_ES1.WORKER_PARTY_ID),5) = HISTORICAL_WORKER.WORKER_PARTY_ID AND AS_OF_DATE >=  HISTORICAL_WORKER.VALID_FROM_TS AND AS_OF_DATE < HISTORICAL_WORKER.VALID_TO_TS
            
LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" ACTIVE_WORKER ON RIGHT(UPPER(FINAL_ES1.WORKER_PARTY_ID),5) = ACTIVE_WORKER.WORKER_PARTY_ID AND ACTIVE_WORKER.CURRENT_RECORD_IND = 'Y' AND ACTIVE_WORKER.ACTIVE_IND = 'Y'
        
INNER JOIN PPNCCWH.CWH_SHARED.DM_DATE DM_DATE ON FINAL_ES1.AS_OF_DATE=DM_DATE.CALENDAR_DT

WHERE (ACTIVE_WORKER.JOB_TITLE_DC IN ('Injury Adjuster', 'Sr. Injury Adjuster', 'Injury Examiner') OR
       HISTORICAL_WORKER.JOB_TITLE_DC IN ('Injury Adjuster', 'Sr. Injury Adjuster', 'Injury Examiner')) 
       
    AND (ACTIVE_WORKER.COST_CENTER_L11_TXT = 'Auto Injury' OR 
    HISTORICAL_WORKER.COST_CENTER_L11_TXT = 'Auto Injury')
And 
(UPPER(HISTORICAL_WORKER.COST_CENTER_NM) NOT LIKE '%PIP MP%' OR
    UPPER(ACTIVE_WORKER.COST_CENTER_NM) NOT LIKE '%PIP MP%') 
    
    AND (UPPER(ACTIVE_WORKER.COST_CENTER_L12_TXT) LIKE ANY ('%3RD%','%3P%','AUTO INJURY') OR 
    UPPER(HISTORICAL_WORKER.COST_CENTER_L12_TXT) LIKE ANY ('%3RD%','%3P%','AUTO INJURY'))
    
    AND END_OF_MONTH >= date(year(date(current_date()))-3 || '-01-01')
)


,ES_FINAL AS(SELECT ES_PREP.AS_OF_DATE
    ,ES_PREP.END_OF_MONTH
    ,ES_PREP.LOSS_LOC_CD
    ,ES_PREP.BASE_LOC_CD
    ,ES_PREP.REC_SYS_ORIG_CD
    ,ES_PREP.WORKER_PARTY_ID
    ,0 AS TOTAL_BI_ORIG_OPEN_QTY
    ,0 AS TOTAL_UM_ORIG_OPEN_QTY
    ,0 AS BI_ORIG_OPEN_QTY
    ,0 AS UM_ORIG_OPEN_QTY
    ,0 AS BI_ORIG_OPEN_QTY_15DLAG
    ,0 AS BI_ORIG_OPEN_QTY_1MOLAG
    ,0 AS UM_ORIG_OPEN_QTY_1MOLAG
    ,0 AS UM_ORIG_OPEN_QTY_2MOLAG
    ,0 AS BI_ORIG_OPEN_QTY_2MOLAG
    ,0 AS BILostToAtty
    ,0 AS UMBILostToAtty
    ,0 AS BILostToAtty1MoLag
    ,0 AS UMBILostToAtty1MoLag
    ,0 ASPSECII_LOST_TO_ATTY_QTY
    ,0 AS PSECII_XPO_ORIGL_OPEN_QTY
    ,0 AS PSECII_LOSTTOSUIT_QTY
    ,ES_PREP.BI_ES15day_QTY 
    ,ES_PREP.UM_ES30day_QTY
    ,ES_PREP.UM_ES60day_QTY
    ,ES_PREP.BI_ES30to60day_QTY
    ,ES_PREP.BI_ES15to30day_QTY
    ,ES_PREP.BI_ES15day_COUNTS_ONLY
    ,ES_PREP.BI_ES15to30day_COUNTS_ONLY
    ,ES_PREP.BI_ES30to60day_COUNTS_ONLY
    ,ES_PREP.UM_ES30day_COUNTS_ONLY
    ,ES_PREP.BI_ES15day_CWOP_COUNTS_ONLY
    ,ES_PREP.BI_ES15to30day_CWOP_COUNTS_ONLY
    ,ES_PREP.BI_ES30to60day_CWOP_COUNTS_ONLY
    ,ES_PREP.UM_ES30day_CWOP_COUNTS_ONLY
    ,ES_PREP.BI_ES_QTY_15DLAG
    ,ES_PREP.BI_ES15Day_QTY_1MOLAG
    ,ES_PREP.BI_ES15to30_QTY_1MOLAG
    ,ES_PREP.UM_ES30Day_QTY_1MOLAG
    ,ES_PREP.UM_ES60Day_QTY_2MOLAG
    ,ES_PREP.BI_ES30to60_QTY_2MOLAG
    ,ES_PREP.BI_ES15to30_QTY_2MOLAG
    ,ES_PREP.BI_ES15Day_QTY_2MOLAG
    ,0 AS BI_OPN_TO_INJOFR_2D_QTY
    ,0 AS UMBI_OPN_TO_INJOFR_30D_QTY
    ,0 AS BI_FIRST_OFFER_COUNT             
    ,0 AS BI_LOSTTOSUIT_QTY
    ,0 AS UMBI_LOSTTOSUIT_QTY
    ,0 AS UIM_NET_INDEMNITY
    ,0 AS UM_NET_INDEMNITY
    ,0 AS UMBI_NET_INDEMNITY
    ,0 AS BI_NET_INDEMNITY
    ,0 AS BI_FCWPin30Days_NET_INDEMNITY
    ,0 AS UMBI_FCWPin30Days_NET_INDEMNITY
    ,0 AS MED_BI_RSV
    ,0 AS MED_UMBI_RSV
    ,0 AS MED_PSECII_RSV
    ,0 AS MED_ALL_RSV
    ,0 AS BI_FCWPin30Days_QTY
    ,0 AS UMBI_FCWPin30Days_QTY
    ,0 AS BI_FCWP_QTY
    ,0 AS UMBI_FCWP_QTY
    ,0 AS UIM_FCWP_QTY
    ,0 AS UM_FCWP_QTY
    ,0 AS PSECII_FCWP_QTY
    ,0 AS PCH_FNOL_ORIG_LIAB_DET_7D_QTY
    ,0 AS PCH_FNOL_TO_ORIG_LIAB_DET_QTY
    ,0 AS EXP_OWNER_LIAB_FRST_OFFR_2D_BI_QTY
    ,0 AS EXP_OWNER_LIAB_FRST_OFFR_BI_QTY
    ,0 AS ACT_AGT_FRST_OFFR_SETTLE_7D_BI_QTY
    ,0 AS ACT_AGT_LIAB_FRST_OFFR_BI_QTY
    ,0 AS ACT_AGT_BI_FRST_OFFR_TOTAL_AMT
    ,0 AS ACT_AGT_BI_FIRST_SETTLE_AMT
    ,0 AS ACT_AGT_BI_FIRST_SETTLE_COUNT
    ,0 AS ACT_AGT_BI_OFFER_CT_DAYS
    ,0 AS ACT_AGT_BI_OFFER_CT_CNT
    ,0 AS ACT_AGT_BI_OFFER_COUNT    
    ,0 AS DAY30_ATTY_BEFORE_OPEN_CNT
    ,0 AS DAY30_EARLY_SETTLE_CNT
    ,0 AS DAY30_LOST_TO_ATTY_CNT 
    ,0 AS DAY30_CWOP_CNT
    ,0 AS DAY30_OPEN_PEND_CNT
    ,0 AS EXP_OWNER_UMBI_TRANSFER_OUT_QTY 
    ,0 AS EXP_OWNER_BI_TRANSFER_OUT_QTY
    ,0 AS EXP_OWNER_ALL_TRANSFER_OUT_QTY
    ,0 AS EXP_OWNER_BI_ORG_OPEN_QTY
    ,0 AS EXP_OWNER_UMBI_ORG_OPEN_QTY
    ,0 AS EXP_OWNER_ALL_ORG_OPEN_QTY
    ,0 AS EXP_OWNER_BI_ORG_CLOSE_QTY
    ,0 AS EXP_OWNER_UMBI_ORG_CLOSE_QTY
    ,0 AS EXP_OWNER_ALL_ORG_CLOSE_QTY
    ,0 AS EXP_OWNER_BI_REOPEN_QTY
    ,0 AS EXP_OWNER_UMBI_REOPEN_QTY
    ,0 AS EXP_OWNER_ALL_REOPEN_QTY
    ,0 AS EXP_OWNER_BI_RECLOSE_QTY
    ,0 AS EXP_OWNER_UMBI_RECLOSE_QTY
    ,0 AS EXP_OWNER_ALL_RECLOSE_QTY
    ,0 AS EXP_OWNER_BI_DELETE_QTY
    ,0 AS EXP_OWNER_UMBI_DELETE_QTY
    ,0 AS EXP_OWNER_ALL_DELETE_QTY
    ,0 AS EXP_OWNER_BI_TRANSFER_IN_QTY 
    ,0 AS EXP_OWNER_UMBI_TRANSFER_IN_QTY
    ,0 AS EXP_OWNER_ALL_TRANSFER_IN_QTY 
    ,0 AS EXP_OWNER_PSECII_ORG_OPEN_QTY
    ,0 AS EXP_OWNER_PSECII_ORG_CLOSE_QTY
    ,0 AS EXP_OWNER_PSECII_REOPEN_QTY
    ,0 AS EXP_OWNER_PSECII_RECLOSE_QTY
    ,0 AS EXP_OWNER_PSECII_DELETE_QTY
    ,0 AS EXP_OWNER_PSECII_TRANSFER_IN_QTY
    ,0 AS EXP_OWNER_PSECII_TRANSFER_OUT_QTY
    ,0 AS MED_BI_PEND
    ,0 AS MED_UMBI_PEND
    ,0 AS MED_PSECII_PEND
    ,0 AS MED_ALL_PEND
    ,DM_DATE.week_end_dt
    ,ACTIVE_SETTLE.INDIV_FULL_NM as ACTIVE_INDIV_FULL_NM
    ,ACTIVE_SETTLE.MANAGER_LEVEL_NM as ACTIVE_MANAGER_LEVEL_NM
    ,ACTIVE_SETTLE.DIRECTOR_LEVEL_NM as ACTIVE_DIRECTOR_LEVEL_NM
    ,ACTIVE_SETTLE.EXEC_DIRECTOR_LEVEL_NM as ACTIVE_EXEC_DIRECTOR_LEVEL_NM
    ,ACTIVE_SETTLE.AVP_LEVEL_NM as ACTIVE_AVP_LEVEL_NM
                ,ACTIVE_SETTLE.REPORT_LEVEL_3_NM AS ACTIVE_EMG_1 
    ,ACTIVE_SETTLE.REPORT_LEVEL_4_NM AS ACTIVE_EMG_2
    ,ACTIVE_SETTLE.JOB_TITLE_DC as ACTIVE_JOB_CLASS_DESC
    ,HISTORICAL_SETTLE.INDIV_FULL_NM AS HISTORICAL_INDIV_FULL_NM
    ,HISTORICAL_SETTLE.MANAGER_LEVEL_NM AS HISTORICAL_MANAGER_LEVEL_NM
    ,HISTORICAL_SETTLE.DIRECTOR_LEVEL_NM AS HISTORICAL_DIRECTOR_LEVEL_NM 
    ,HISTORICAL_SETTLE.EXEC_DIRECTOR_LEVEL_NM as HISTORICAL_EXEC_DIRECTOR_LEVEL_NM
    ,HISTORICAL_SETTLE.AVP_LEVEL_NM as HISTORICAL_AVP_LEVEL_NM
                ,HISTORICAL_SETTLE.REPORT_LEVEL_3_NM AS HISTORICAL_EMG_1 
    ,HISTORICAL_SETTLE.REPORT_LEVEL_4_NM AS HISTORICAL_EMG_2
    ,HISTORICAL_SETTLE.JOB_TITLE_DC as HISTORICAL_JOB_CLASS_DESC  

  FROM ES_PREP
  LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" HISTORICAL_SETTLE ON RIGHT(UPPER(ES_PREP.WORKER_PARTY_ID),5) = HISTORICAL_SETTLE.WORKER_PARTY_ID 
  AND ES_PREP.AS_OF_DATE >= Date(HISTORICAL_SETTLE.VALID_FROM_TS) AND ES_PREP.AS_OF_DATE < Date(HISTORICAL_SETTLE.VALID_TO_TS) 
          LEFT JOIN "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" ACTIVE_SETTLE ON RIGHT(UPPER(ES_PREP.WORKER_PARTY_ID),5) = ACTIVE_SETTLE.WORKER_PARTY_ID 
            AND ACTIVE_SETTLE.CURRENT_RECORD_IND = 'Y' AND ACTIVE_SETTLE.ACTIVE_IND = 'Y'
INNER JOIN PPNCCWH.CWH_SHARED.DM_DATE DM_DATE ON ES_PREP.AS_OF_DATE=DM_DATE.CALENDAR_DT
WHERE (ACTIVE_SETTLE.JOB_TITLE_DC IN ('Injury Adjuster', 'Sr. Injury Adjuster', 'Injury Examiner') OR
       HISTORICAL_SETTLE.JOB_TITLE_DC IN ('Injury Adjuster', 'Sr. Injury Adjuster', 'Injury Examiner')) 
       
    AND (ACTIVE_SETTLE.COST_CENTER_L11_TXT = 'Auto Injury' OR 
    HISTORICAL_SETTLE.COST_CENTER_L11_TXT = 'Auto Injury')
And 
(UPPER(HISTORICAL_SETTLE.COST_CENTER_NM) NOT LIKE '%PIP MP%' OR
    UPPER(ACTIVE_SETTLE.COST_CENTER_NM) NOT LIKE '%PIP MP%') 
    
    AND (UPPER(ACTIVE_SETTLE.COST_CENTER_L12_TXT) LIKE ANY ('%3RD%','%3P%','AUTO INJURY') OR 
    UPPER(HISTORICAL_SETTLE.COST_CENTER_L12_TXT) LIKE ANY ('%3RD%','%3P%','AUTO INJURY'))
)

--THE FINAL UNION IS REQUIRED BECAUSE FOR EARLY SETTLEMENT % THE NUMERATOR IS ES COUNTS BY THE SETTLEMENT ACTION AGENT AND DENOMINATOR IS EXPO COUNT BY EXPOSURE OPENER 
,EarlySettle_1 as (
SELECT * FROM METRICS where as_of_date <= current_date()
UNION ALL
SELECT * FROM ES_FINAL where as_of_date <= current_date()
)

,daily_data AS (
    -- Step 1: Filter and pull your raw metrics from the FINAL table
    -- Grabbing last 25 months to support the YoY comparison accurately
    SELECT
        END_OF_MONTH AS MONTH_END_DT,
        bi_ES_QTY_15DLAG,
        BI_ORIG_OPEN_QTY_15DLAG
    FROM EarlySettle_1
    WHERE MONTH_END_DT >= DATE_TRUNC('month', DATEADD(month, -25, CURRENT_DATE()))
    AND HISTORICAL_JOB_CLASS_DESC IN ('Injury Adjuster')
   
),
monthly_aggregated AS (
    -- Step 2: Group by the truncated month to get clean, unique monthly sums
    SELECT
        DATE_TRUNC('month', MONTH_END_DT) AS report_month,
        SUM(bi_ES_QTY_15DLAG) AS monthly_sum_es_qty,
        SUM(BI_ORIG_OPEN_QTY_15DLAG) AS monthly_sum_open_qty
    FROM daily_data
    GROUP BY 1
),

time_series_metrics AS (
    -- Step 3: Run window functions on the clean monthly sums
    SELECT
        report_month,
        monthly_sum_es_qty,
        monthly_sum_open_qty,
        -- --- MoM (Previous Month: 1 Month Back) ---
        LAG(monthly_sum_es_qty, 1) OVER (ORDER BY report_month) AS prev_month_sum_es,
        LAG(monthly_sum_open_qty, 1) OVER (ORDER BY report_month) AS prev_month_sum_open,
        -- --- YoY (Same Month Last Year: 12 Months Back) ---
        LAG(monthly_sum_es_qty, 12) OVER (ORDER BY report_month) AS prev_year_sum_es,
        LAG(monthly_sum_open_qty, 12) OVER (ORDER BY report_month) AS prev_year_sum_open,
        -- --- YTD (Cumulative Sums resetting every Jan 1st) ---
        SUM(monthly_sum_es_qty) OVER (
            PARTITION BY YEAR(report_month)
            ORDER BY report_month
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS ytd_sum_es,
        SUM(monthly_sum_open_qty) OVER (
            PARTITION BY YEAR(report_month)
            ORDER BY report_month
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS ytd_sum_open
    FROM monthly_aggregated
)
-- Step 4: Perform divisions dynamically, resolving zero and null states
,early_settle_Final as (
SELECT
    report_month,
    -- 1. MTD (Weighted Ratio for Current Month)
    ROUND(DIV0(monthly_sum_es_qty, monthly_sum_open_qty) * 100, 1) AS MTD_Injury_Rate,
    -- 2. MoM Change (Percentage point difference compared to last month)
    ROUND((DIV0(monthly_sum_es_qty, monthly_sum_open_qty) - DIV0(prev_month_sum_es, prev_month_sum_open)) *100, 1) AS MoM_Change,
    -- 3. YoY Change (Percentage point difference compared to same month last year)
    ROUND( (DIV0(monthly_sum_es_qty, monthly_sum_open_qty) - DIV0(prev_year_sum_es, prev_year_sum_open)) * 100, 1) AS YoY_Change,
    -- 4. YTD (Year-to-Date Weighted Ratio)
    ROUND(DIV0(ytd_sum_es, ytd_sum_open) * 100,1) AS YTD_Injury_Rate
FROM time_series_metrics
-- Retrieve only the single latest month
QUALIFY ROW_NUMBER() OVER (ORDER BY report_month DESC) =1
)
---select * from early_settle_Final

---------------------------Atty @30 Injury metric --------------------------------------------
,FIN_ATTY_AT_OPEN AS (
    SELECT
        EXPOSURE.XPO_ORIGL_OPEN_DT
        , DATE.WEEK_END_FRIDAY_DT AS DEVELOPED_WEEK_END_FRIDAY_DT
        , DATEADD(DAY, 30, EXPOSURE.XPO_ORIGL_OPEN_DT) AS EXPOSURE_DEVELOPED_30DAYS
        , 1 AS XPO_ORIGL_OPEN_QTY
        , LOSS_DT
        , LOSS.LOSS_LOC_CD
        , LOSS.REC_SYS_ORIG_CD
        , EXPOSURE.PNC_LOSS_SK
        , CASE WHEN ATTORNEY.ATTY_ADD_DT >= '1900-01-01' AND ATTORNEY.ATTY_ADD_DT <= EXPOSURE.XPO_ORIGL_OPEN_DT THEN 'Attorney Before Exposure Open'
		    WHEN ATTORNEY.ATTY_ADD_DT >= '1900-01-01' AND ATTORNEY.ATTY_ADD_DT > EXPOSURE.XPO_ORIGL_OPEN_DT THEN 'Lost To Attorney After Exposure Open' 
		    ELSE 'No Attorney' END LOST_TO_ATTORNEY_EXPOSURE_OPEN
        , IFF(ATTORNEY.ATTY_REP_IND = 'Y' AND LOST_TO_ATTORNEY_EXPOSURE_OPEN = 'Attorney Before Exposure Open', 1, 0) ATTORNEY_AT_OPEN
        , ATTORNEY.ATTY_ADD_DT
        , LOSS.NI_MBR_NR
        , PARTY.LOSS_PRTY_NM
        , LOSS.LOSS_RPT_SEQ_NR
        , EXPOSURE.CLM_GRP_LEV_5_DC
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPOSURE
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON EXPOSURE.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY PARTY ON PARTY.LOSS_PARTY_SK = EXPOSURE.LOSS_PARTY_SK AND PARTY.CUR_VER_IND = 'Y'
-- ATTORNEY ADDED DATE 
        LEFT JOIN
            (SELECT 
                MIN(FACT_EFFECTIVE_DT) AS ATTY_ADD_DT
                , LOSS_PARTY_SK
                , ATTY_REP_IND
            FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY 
            WHERE ATTY_REP_IND = 'Y'
                AND LOSS_PARTY_SK IN (SELECT LOSS_PARTY_SK FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE WHERE CLM_GRP_LEV_5_DC IN('BI', 'UMBI') AND CUR_VER_IND = 'Y')
            GROUP BY 2,3) ATTORNEY
            ON EXPOSURE.LOSS_PARTY_SK = ATTORNEY.LOSS_PARTY_SK
        LEFT JOIN IPENTPNCENTERPRISE.REFERENCE_TO_PNC.SV_I_UTL_DM_DATE DATE ON DATEADD(DAY, 30,EXPOSURE.XPO_ORIGL_OPEN_DT) = DATE.CALENDAR_DT
    WHERE 
        CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
        AND EXPOSURE.CUR_VER_IND = 'Y' AND EXPOSURE.XPO_STAT_DC <> 'VOID'
        AND EXPOSURE.XPO_ORIGL_OPEN_DT >= DATE(YEAR(DATE(CURRENT_DATE()))-3 || '-01-01') -30
        AND PNC_LINE_OF_BUS_DC  = 'PERSONAL AUTO' AND LOSS_DOM_FGN_LOC_DC <> 'FOREIGN'
)
, ATTORNEY_AT_OPEN_METRIC AS (
    SELECT 
         LAST_DAY(EXPOSURE_DEVELOPED_30DAYS) AS MONTH_END_DT
        , CLM_GRP_LEV_5_DC AS STD_COV_CTGY_DC
        , SUM(ATTORNEY_AT_OPEN) AS ATTY_AT_OPEN_QTY
        , SUM(XPO_ORIGL_OPEN_QTY) AS XPO_ORIGL_OPEN_QTY
    FROM FIN_ATTY_AT_OPEN
    GROUP BY 1,2
)

/*Lost to Attorney Metric*/
, EXPOSURE_atty AS (
    SELECT
        PNC_LOSS_SK
        , LOSS_PARTY_SK
        , LOSS_EXPOSURE_SK
        , FACT_EFFECTIVE_DT
        , FACT_EFFECTIVE_TS
        , XPO_ORIGL_OPEN_TS
        , XPO_ORIGL_OPEN_DT
        , IFF(XPO_REOP_TS = '1800-01-01', XPO_ORIGL_OPEN_TS, XPO_REOP_TS) AS XPO_LATEST_OPEN_TS
        , XPO_ORIGL_OPEN_QTY
        , XPO_ORIGL_CLS_QTY
        , XPO_RECL_QTY
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPOSURE
    WHERE 
        CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
        AND YEAR(FACT_EFFECTIVE_DT) >= YEAR(CURRENT_DATE()) -5
)
, EXP_CWP_atty AS (
    SELECT
        EXPOSURE.PNC_LOSS_SK
        , EXPOSURE.LOSS_EXPOSURE_SK
        , EXPOSURE.FACT_EFFECTIVE_DT
        , EXPOSURE.FACT_EFFECTIVE_TS
        , EXPOSURE.LOSS_PARTY_SK
        , EXPOSURE.XPO_ORIGL_OPEN_TS
        , EXPOSURE.XPO_ORIGL_OPEN_DT
        , MAX(EXPOSURE.XPO_ORIGL_OPEN_QTY) AS XPO_ORIGL_OPEN_QTY
        , MAX(EXPOSURE.XPO_ORIGL_CLS_QTY) AS XPO_ORIGL_CLS_QTY
        , MAX(EXPOSURE.XPO_RECL_QTY) AS XPO_RECL_QTY
        , IFF(SUM(NVL(ALLOCATION.ALLOC_STD_INDM_AMT, 0)) > 0
        , MAX(XPO_ORIGL_CLS_QTY + XPO_RECL_QTY), 0) AS XPO_CWP_QTY
    FROM EXPOSURE_atty exposure
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION ALLOCATION ON (
            EXPOSURE.LOSS_EXPOSURE_SK = ALLOCATION.LOSS_EXPOSURE_SK
            AND ALLOCATION.FACT_EFFECTIVE_TS BETWEEN XPO_ORIGL_OPEN_TS AND EXPOSURE.FACT_EFFECTIVE_TS)
    GROUP BY 1,2,3,4,5,6,7
)
, EXPOSURE_FINAL AS (
    SELECT 
        EXP_CWP.*
        , CASE WHEN XPO_CWP_QTY = 1 THEN IFF(ROW_NUMBER() OVER ( PARTITION BY LOSS_EXPOSURE_SK, XPO_CWP_QTY ORDER BY FACT_EFFECTIVE_TS) = 1, XPO_CWP_QTY, 0) ELSE 0 END AS XPO_FCWP_QTY_1
        , IFF(XPO_FCWP_QTY_1 = 1, TIMESTAMPDIFF('DAY', XPO_ORIGL_OPEN_DT, FACT_EFFECTIVE_DT), 0) AS ORIG_OPEN_TO_FCWP_DAYS
        , IFF(XPO_FCWP_QTY_1 = 1 AND ORIG_OPEN_TO_FCWP_DAYS <= 30, 1, 0) AS EARLY_SETTLEMENT_QTY
    FROM EXP_CWP_atty exp_cwp
)
, FIN_LOST_TO_ATTORNEY AS (
    SELECT
        EXPOSURE.XPO_ORIGL_OPEN_DT
        -- , DT.WEEK_END_FRIDAY_DT AS DEVELOPED_WEEK_END_FRIDAY_DT
        , DATEADD(DAY, 30, EXPOSURE.XPO_ORIGL_OPEN_DT) AS EXPOSURE_DEVELOPED_30DAYS
        , 1 AS XPO_ORIGL_OPEN_QTY
        , XPO_FCWP_QTY_1
        , LOSS_DT
        , LOSS.LOSS_LOC_CD
        , OPEN_AA.OPEN_AA_EMP_NR
        , LOSS.REC_SYS_ORIG_CD
        , EARLY_SETTLEMENT_QTY
        , EXPOSURE.PNC_LOSS_SK
        , JOB_CLASS_DESC
        , CLM_GRP_LEV_5_DC
        , CASE 
            WHEN ATTORNEY.ATTY_ADD_DT >= '1900-01-01' AND ATTORNEY.ATTY_ADD_DT <= EXPOSURE.XPO_ORIGL_OPEN_DT THEN 'Attorney Before Exposure Open' 
            WHEN ATTORNEY.ATTY_ADD_DT >= '1900-01-01' AND ATTORNEY.ATTY_ADD_DT > EXPOSURE.XPO_ORIGL_OPEN_DT THEN 'Lost to Attorney After Exposure Open'
            ELSE 'No Attorney' END AS LOST_TO_ATTORNEY_EXPOSURE_OPEN
        , IFF(ATTORNEY.ATTY_REP_IND = 'Y', TIMESTAMPDIFF('DAY', EXPOSURE.XPO_ORIGL_OPEN_DT, ATTORNEY.ATTY_ADD_DT), 0) AS ORG_OPEN_TO_ATTY_ADDED_DAYS
        , IFF(ATTORNEY.ATTY_REP_IND = 'Y' AND ORG_OPEN_TO_ATTY_ADDED_DAYS BETWEEN 0 AND 30, 1, 0) AS ATTY_REP_30DAYS
        , ATTORNEY.ATTY_ADD_DT
        , LOSS.NI_MBR_NR
        , PARTY.LOSS_PRTY_NM
        , LOSS.LOSS_RPT_SEQ_NR
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPOSURE
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON EXPOSURE.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY PARTY ON PARTY.LOSS_PARTY_SK = EXPOSURE.LOSS_PARTY_SK AND PARTY.CUR_VER_IND = 'Y' 
    /*INITIAL EXPOSURE OPEN ACTION AGENT */ 
        LEFT JOIN (
            SELECT 
                XPO_ACT_AGT_EMP_NR AS OPEN_AA_EMP_NR
                , LOSS_EXPOSURE_SK
                , WORKER_REPORT.JOB_TITLE_DC AS JOB_CLASS_DESC
            FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPOSURE
                 LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WORKER_REPORT ON upper(right(EXPOSURE.XPO_ACT_AGT_EMP_NR, 5)) = WORKER_REPORT.WORKER_PARTY_ID  
                    AND EXPOSURE.FACT_EFFECTIVE_DT >= DATE(WORKER_REPORT.VALID_FROM_TS) AND EXPOSURE.FACT_EFFECTIVE_DT < DATE(WORKER_REPORT.VALID_TO_TS)
                 
                 
                 
                 /*LEFT JOIN IPENTPNCENTERPRISE.REFERENCE_TO_PNC.V_S_M_CWF_DM_WORKER_RPT WORKER_REPORT ON EXPOSURE.XPO_ACT_AGT_EMP_NR = WORKER_REPORT.WORKER_PARTY_ID
                    AND WORKER_REPORT.VALID_TO_DT >= EXPOSURE.FACT_EFFECTIVE_DT 
                    AND WORKER_REPORT.VALID_FROM_DT <= EXPOSURE.FACT_EFFECTIVE_DT*/
            WHERE 
                CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
                AND XPO_ORIGL_OPEN_QTY = 1
            ) OPEN_AA ON OPEN_AA.LOSS_EXPOSURE_SK = EXPOSURE.LOSS_EXPOSURE_SK
           /*ATTORNEY ADDED DATE*/ 
           LEFT JOIN (
               SELECT
                   MIN(FACT_EFFECTIVE_DT) AS ATTY_ADD_DT
                   , LOSS_PARTY_SK
                   , ATTY_REP_IND
                FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY
                WHERE 
                    ATTY_REP_IND = 'Y' 
                    AND LOSS_PARTY_SK IN ( 
                        SELECT LOSS_PARTY_SK FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE WHERE CLM_GRP_LEV_5_DC IN ('BI', 'UMIB') AND CUR_VER_IND = 'Y')
                GROUP BY 2,3
           ) ATTORNEY ON EXPOSURE.LOSS_PARTY_SK = ATTORNEY.LOSS_PARTY_SK 
           LEFT JOIN EXPOSURE_FINAL ON EXPOSURE_FINAL.LOSS_EXPOSURE_SK = EXPOSURE.LOSS_EXPOSURE_SK AND EXPOSURE_FINAL.XPO_FCWP_QTY_1 = 1
        --    LEFT JOIN IPENTPNCENTERPRISE.REFERENCE_TO_PNC.V_S_I_UTL_DM_DATE DT ON DATEADD(DAY, 30, EXPOSURE.XPO_ORIGL_OPEN_DT) = DT.CALENDAR_DT
        WHERE
            CLM_GRP_LEV_5_DC IN ('BI', 'UMBI')
            AND EXPOSURE.CUR_VER_IND = 'Y' 
            AND EXPOSURE.XPO_STAT_DC <> 'VOID'
            AND EXPOSURE.XPO_ORIGL_OPEN_DT >= DATE(YEAR(DATE(CURRENT_DATE())) -3 || '-01-01') - 30
            AND PNC_LINE_OF_BUS_DC = 'PERSONAL AUTO'
            AND LOSS_DOM_FGN_LOC_DC <> 'FOREIGN'
            AND LOST_TO_ATTORNEY_EXPOSURE_OPEN <> 'Attorney Before Exposure Open'
)
, LOST_TO_ATTORNEY_METRIC AS(
    SELECT
         SUM(ATTY_REP_30DAYS) AS ATTY_REP_30DAYS
         , SUM(XPO_ORIGL_OPEN_QTY) AS ORIG_OPEN_FOR_LOST_TO_ATTORNEY_METRIC
        , LAST_DAY(EXPOSURE_DEVELOPED_30DAYS) AS MONTH_END_DT
        , CLM_GRP_LEV_5_DC AS STD_COV_CTGY_DC
    FROM FIN_LOST_TO_ATTORNEY
    GROUP BY 3,4
)
/*Early Settlement metric*/ 




/*BI - Combined Attorney Representation Rate*/
, EXPOSURE_atty AS (	
    SELECT 
        PNC_LOSS_SK		
        , LOSS_PARTY_SK		
        , LOSS_EXPOSURE_SK		
        , FACT_EFFECTIVE_DT		
        , FACT_EFFECTIVE_TS		
        , XPO_ORIGL_OPEN_TS		
        , XPO_ORIGL_OPEN_DT		
        , IFF(XPO_REOP_TS = '1800-01-01', XPO_ORIGL_OPEN_TS, XPO_REOP_TS) AS XPO_LTST_OPEN_TS		
        , XPO_ORIGL_OPEN_QTY		
        , XPO_ORIGL_CLS_QTY		
        , XPO_RECL_QTY	
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE	
    WHERE CLM_GRP_LEV_5_DC IN ('BI','UMBI')		
        AND YEAR(FACT_EFFECTIVE_DT) >= YEAR(CURRENT_DATE ()) - 5
)  	
, EXP_CWP_atty AS (	
    SELECT 
        EXPOSURE.PNC_LOSS_SK		
        , EXPOSURE.LOSS_EXPOSURE_SK		
        , EXPOSURE.FACT_EFFECTIVE_DT		
        , EXPOSURE.FACT_EFFECTIVE_TS		
        , EXPOSURE.LOSS_PARTY_SK		
        , EXPOSURE.XPO_ORIGL_OPEN_TS	
        , EXPOSURE.XPO_ORIGL_OPEN_DT		
        , MAX(EXPOSURE.XPO_ORIGL_OPEN_QTY) AS XPO_ORIGL_OPEN_QTY		
        , MAX(EXPOSURE.XPO_ORIGL_CLS_QTY) AS XPO_ORIGL_CLS_QTY		
        , MAX(EXPOSURE.XPO_RECL_QTY) AS XPO_RECL_QTY		
        , IFF(SUM(NVL(ALLOCATION.ALLOC_STD_INDM_AMT, 0)) > 0, MAX(XPO_ORIGL_CLS_QTY + XPO_RECL_QTY), 0) AS XPO_CWP_QTY	
    FROM EXPOSURE_atty Exposure	
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION ALLOCATION ON (EXPOSURE.LOSS_EXPOSURE_SK = ALLOCATION.LOSS_EXPOSURE_SK			
            AND ALLOCATION.FACT_EFFECTIVE_TS BETWEEN XPO_ORIGL_OPEN_TS	AND EXPOSURE.FACT_EFFECTIVE_TS)	
    GROUP BY 1,2,3,4,5,6,7
)  	
 ,EXP_FINAL_atty AS (	
    SELECT 
        EXP_CWP.*			
        , CASE WHEN XPO_CWP_QTY = 1 THEN IFF(ROW_NUMBER() OVER (PARTITION BY LOSS_EXPOSURE_SK,XPO_CWP_QTY ORDER BY FACT_EFFECTIVE_TS) = 1, XPO_CWP_QTY, 0) ELSE 0 END AS XPO_FCWP_QTY_1		
        , IFF(XPO_FCWP_QTY_1 = 1, TIMESTAMPDIFF('DAY', XPO_ORIGL_OPEN_DT, FACT_EFFECTIVE_DT), 0) AS ORIG_OPN_TO_FCWP_DAYS	
        , IFF(XPO_FCWP_QTY_1 = 1AND ORIG_OPN_TO_FCWP_DAYS <= 30, 1, 0) AS EARLY_SETTLEMENT_QTY	
    FROM EXP_CWP_atty exp_cwp
)    
, COMBINED_FIN_atty AS (	
    SELECT 
        EXPOSURE.XPO_ORIGL_OPEN_DT	
        -- , DT.WEEK_END_FRIDAY_DT AS DEVELOPED_WEEK_END_FRIDAY_DT	
        , DATEADD(DAY, 30, EXPOSURE.XPO_ORIGL_OPEN_DT) AS EXPO_DEVELOPED_30DAYS		
        , 1 AS XPO_ORIGL_OPEN_QTY
        , XPO_FCWP_QTY_1	
        , LOSS_DT		
        , LOSS.LOSS_LOC_CD	
        , OPEN_AA.OPEN_AA_EMP_NR
        , LOSS.REC_SYS_ORIG_CD	
        , EARLY_SETTLEMENT_QTY	
        , EXPOSURE.PNC_LOSS_SK	
        , CLM_GRP_LEV_5_DC	
        , JOB_CLASS_DESC		
        , CASE 			
            WHEN ATTY.ATTY_ADD_DT >= '1900-01-01' AND ATTY.ATTY_ADD_DT <= EXPOSURE.XPO_ORIGL_OPEN_DT THEN 'ATTORNEY BEFORE EXPOSURE OPEN'		
            WHEN ATTY.ATTY_ADD_DT >= '1900-01-01' AND ATTY.ATTY_ADD_DT > EXPOSURE.XPO_ORIGL_OPEN_DT THEN 'LOST TO ATTORNEY AFTER EXPOSURE OPEN'			
            ELSE 'NO ATTORNEY' END LOSTTOATTORNEY_EXP_OPEN	
        , IFF(ATTY.ATTY_REP_IND = 'Y', TIMESTAMPDIFF('DAY', EXPOSURE.XPO_ORIGL_OPEN_DT, ATTY.ATTY_ADD_DT), 0) AS ORG_OPEN_TO_ATTY_ADDED_DAYS		
        , IFF(ATTY.ATTY_REP_IND = 'Y' AND ORG_OPEN_TO_ATTY_ADDED_DAYS <= 30, 1, 0) AS ATTY_REP_30DAYS		
        , ATTY.ATTY_ADD_DT	
        , LOSS.NI_MBR_NR		
        , PARTY.LOSS_PRTY_NM		
        , LOSS.LOSS_RPT_SEQ_NR	
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPOSURE	
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON EXPOSURE.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'	
        LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY PARTY ON PARTY.LOSS_PARTY_SK = EXPOSURE.LOSS_PARTY_SK AND PARTY.CUR_VER_IND = 'Y'      
        LEFT JOIN (
            SELECT 
                XPO_ACT_AGT_EMP_NR AS OPEN_AA_EMP_NR		
                , LOSS_EXPOSURE_SK		
                , WKRPT.JOB_CLASS_DESC	
            FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E	
                LEFT JOIN IPENTPNCENTERPRISE.REFERENCE_TO_PNC.V_S_M_CWF_DM_WORKER_RPT WKRPT ON E.XPO_ACT_AGT_EMP_NR = WKRPT.WORKER_PARTY_ID		
                    AND WKRPT.VALID_TO_DT >= E.FACT_EFFECTIVE_DT AND WKRPT.VALID_FROM_DT <= E.FACT_EFFECTIVE_DT	
            WHERE CLM_GRP_LEV_5_DC IN ('BI','UMBI')			
                AND XPO_ORIGL_OPEN_QTY = 1) OPEN_AA ON OPEN_AA.LOSS_EXPOSURE_SK = EXPOSURE.LOSS_EXPOSURE_SK     
        LEFT JOIN (
            SELECT 
                MIN(FACT_EFFECTIVE_DT) AS ATTY_ADD_DT			
                , LOSS_PARTY_SK			
                , ATTY_REP_IND		
            FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY		
            WHERE 
                ATTY_REP_IND = 'Y'			
                AND LOSS_PARTY_SK IN (			
                    SELECT LOSS_PARTY_SK FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE WHERE CLM_GRP_LEV_5_DC IN ('BI','UMBI') AND CUR_VER_IND = 'Y')
            GROUP BY 2,3) ATTY ON EXPOSURE.LOSS_PARTY_SK = ATTY.LOSS_PARTY_SK  	
        LEFT JOIN EXP_FINAL_atty EXP_FINAL ON EXP_FINAL.LOSS_EXPOSURE_SK = EXPOSURE.LOSS_EXPOSURE_SK AND EXP_FINAL.XPO_FCWP_QTY_1 = 1	
        -- LEFT JOIN IPENTPNCENTERPRISE.REFERENCE_TO_PNC.V_S_I_UTL_DM_DATE DT ON DATEADD(DAY, 30, EXPOSURE.XPO_ORIGL_OPEN_DT) = DT.CALENDAR_DT  	
    WHERE 
        CLM_GRP_LEV_5_DC IN ('BI','UMBI')		
        AND EXPOSURE.CUR_VER_IND = 'Y'		
        AND EXPOSURE.XPO_STAT_DC <> 'VOID'		
        AND EXPOSURE.XPO_ORIGL_OPEN_DT >= DATE (YEAR(DATE (CURRENT_DATE ())) - 3 || '-01-01') - 30		
        AND PNC_LINE_OF_BUS_DC = 'PERSONAL AUTO'		
        AND LOSS_DOM_FGN_LOC_DC <> 'FOREIGN'  	
)
, COMBINED_ATTORNEY_REP_RATE_METRIC AS (
    SELECT 
        SUM(ATTY_REP_30DAYS) AS ATTY_REP_30DAYS_COMBINED
        , SUM(XPO_ORIGL_OPEN_QTY) AS ORIG_OPEN_FOR_COMBINED_ATTORNEY_METRIC
        , LAST_DAY(EXPO_DEVELOPED_30DAYS) AS MONTH_END_DT
        , CLM_GRP_LEV_5_DC AS STD_COV_CTGY_DC
    FROM COMBINED_FIN_atty
    GROUP BY 3,4
)
/*Net Salvage % of ACV metric*/
, LOSS_ITEM_atty
AS (
	SELECT OFFER.PNC_LOSS_SK
		,OFFER.LOSS_DAMAGED_SUBJECT_SK
		,OFFER.LOSS_OFFR_SUBTYP_DC
		,VEHICLE.LOSS_DAMAGED_SUBJECT_SEQ_NR
		,VEHICLE.VIN_NR
		,CASE 
			WHEN (
					LOSS_OFFR_STAT_DC = 'ACCEPTED'
					OR LOSS_OFFR_STAT_DC = 'ACCEPTED DIGITALLY'
					)
				THEN 'ACCEPTED'
			ELSE 'NOT ACCEPTED'
			END AS STATUS_DC
		,ROW_NUMBER() OVER (
			PARTITION BY OFFER.PNC_LOSS_SK
			,OFFER.LOSS_DAMAGED_SUBJECT_SK ORDER BY STATUS_DC ASC
				,OFFER.LOSS_OFFR_SEQ_NR DESC NULLS LAST
			) AS LAST_ITEM
		,OFFER.LOSS_OFFR_ACV_PRE_TTL_AMT AS MAX_ACV_ACCEPTED
	FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_DAMAGED_SUBJECT AS VEHICLE
	INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_OFFER AS OFFER ON OFFER.PNC_LOSS_SK = VEHICLE.PNC_LOSS_SK
		AND OFFER.LOSS_DAMAGED_SUBJECT_SK = VEHICLE.LOSS_DAMAGED_SUBJECT_SK
	WHERE VEHICLE.CUR_VER_IND = 'Y'
		AND LOSS_OFFR_STAT_DC <> 'WITHDRAWN'
		AND OFFER.CUR_VER_IND = 'Y'
		AND OFFER.LOSS_OFFR_TYPE_DC = 'AUTO TOTAL LOSS' QUALIFY LAST_ITEM = 1
	)
	,LCWS_SALVAGE_atty
AS (
	SELECT ALLOCATION.FACT_EFFECTIVE_TS
		,ALLOCATION.PNC_LOSS_SK
		,LOSS.NI_MBR_NR
		,LOSS.LOSS_RPT_SEQ_NR
		,LOSS.LOSS_SYS_ORIG_CD
		,LOSS.LOSS_DT
		,ALLOCATION.LOSS_DAMAGED_SUBJECT_SK
		,ALLOCATION.ALLOC_RSN_DC
		,ALLOCATION.LOSS_MNTRY_TRANS_TYPE_DC
		,ALLOCATION.LOSS_ALLOCATION_SK
		-- credits show as negative and debits show positive for accurate summing		
		,ALLOC_USD_AMT
		,ALLOCATION.ALLOC_RCVRY_RSN_LEV_2_DC
	FROM PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_ALLOCATION AS ALLOCATION
	INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS AS LOSS ON ALLOCATION.PNC_LOSS_SK = LOSS.PNC_LOSS_SK
		AND LOSS.CUR_VER_IND = 'Y'
    ) 
	,COMB_PAYMENTS_atty
AS (
	SELECT SALVAGE.PNC_LOSS_SK AS PNC_LOSS_SK
		,SALVAGE.LOSS_DT
		,SALVAGE.NI_MBR_NR AS "Member Number"
		,SALVAGE.LOSS_RPT_SEQ_NR AS "LR"
		,SALVAGE.LOSS_SYS_ORIG_CD
		,SALVAGE.LOSS_DAMAGED_SUBJECT_SK AS "Loss Item Number"
		,NVL(LOSS_ITEM.MAX_ACV_ACCEPTED, 0) AS "Max ACV Pre-TTL Accepted"
		,LOSS_ITEM.LOSS_OFFR_SUBTYP_DC
		,LOSS_ITEM.VIN_NR
		,LOSS_ITEM.LOSS_DAMAGED_SUBJECT_SEQ_NR
		,SUM(IFF(ALLOC_RSN_DC = 'GROSS SALVAGE RECOVERY', ALLOC_USD_AMT, 0)) AS GROSS_SALVAGE
	    ,MAX(IFF(ALLOC_RSN_DC = 'GROSS SALVAGE RECOVERY', FACT_EFFECTIVE_TS, NULL)) AS GROSS_SALVAGE_LAST_PAYMENT_DATE
	    ,SUM(IFF(ALLOC_RSN_DC = 'SALVAGE EXP', ALLOC_USD_AMT, 0)) AS SALVAGE_EXPENSE
	    ,MAX(IFF(ALLOC_RSN_DC = 'SALVAGE EXP', FACT_EFFECTIVE_TS, NULL)) AS SALVAGE_EXPENSE_LAST_PAYMENT_DATE
	    ,SUM(IFF(ALLOC_RSN_DC = 'INITIAL STORAGE', ALLOC_USD_AMT, 0)) AS INITIAL_STORAGE
	    ,MAX(IFF(ALLOC_RSN_DC = 'INITIAL STORAGE', FACT_EFFECTIVE_TS, NULL)) AS INITIAL_STORAGE_LAST_PAYMENT_DATE
	    ,SUM(IFF(ALLOC_RSN_DC = 'INITIAL TOW', ALLOC_USD_AMT, 0)) AS INITIAL_TOW
	    ,MAX(IFF(ALLOC_RSN_DC = 'INITIAL TOW', FACT_EFFECTIVE_TS, NULL)) AS INITIAL_TOW_LAST_PAYMENT_DATE
	    ,SUM(IFF(ALLOC_RSN_DC = 'OTHER INITIAL FEES', ALLOC_USD_AMT, 0)) AS OTHER_INITIAL_FEES
	    ,MAX(IFF(ALLOC_RSN_DC = 'OTHER INITIAL FEES', FACT_EFFECTIVE_TS, NULL)) AS OTHER_INITIAL_FEES_PAYMENT_DATE
	    ,SUM(IFF(ALLOC_RSN_DC = 'POOL CREDIT (RECOVERY)', ALLOC_USD_AMT, 0)) AS POOL_CREDIT
	   ,MAX(IFF(ALLOC_RSN_DC = 'POOL CREDIT (RECOVERY)', FACT_EFFECTIVE_TS, NULL)) AS POOL_CREDIT_LAST_PAYMENT_DATE
	    ,SUM(IFF(ALLOC_RCVRY_RSN_LEV_2_DC = ('COMBINED SALVAGE EXPENSE'), ALLOC_USD_AMT, 0)) AS COMBINED_SALVAGE_EXPENSE
	    ,MAX(IFF(ALLOC_RCVRY_RSN_LEV_2_DC = ('COMBINED SALVAGE EXPENSE'), FACT_EFFECTIVE_TS, NULL)) AS COMBINED_SALVAGE_EXPENSE_LAST_PAYMENT_DATE
        ,SUM(IFF(ALLOC_RSN_DC IN (
				'INITIAL TOW'
				,'INITIAL STORAGE'
                ,'OTHER INITIAL FEES'
				), ALLOC_USD_AMT, 0)) AS FRONT_END_CHARGES
        --,MAX(FACT_EFFECTIVE_TS) AS LAST_SALVAGE_PAYMENT_DT
        ,MAX(CASE 
				WHEN ALLOC_RSN_DC IN (
						'GROSS SALVAGE RECOVERY'
						,'SALVAGE EXP'
						,'INITIAL STORAGE'
						,'INITIAL TOW'
						,'OTHER INITIAL FEES'
						,'POOL CREDIT (RECOVERY)'
						,'COMBINED SALVAGE EXPENSE'
						)
					THEN FACT_EFFECTIVE_TS
				ELSE NULL
				END) AS LAST_SALVAGE_PAYMENT_DT
	FROM LCWS_SALVAGE_atty AS SALVAGE
	INNER JOIN LOSS_ITEM_atty LOSS_ITEM ON LOSS_ITEM.PNC_LOSS_SK = SALVAGE.PNC_LOSS_SK
		AND LOSS_ITEM.LOSS_DAMAGED_SUBJECT_SK = SALVAGE.LOSS_DAMAGED_SUBJECT_SK
	GROUP BY ALL
	)
	,ACV_METRIC
AS (
	SELECT LAST_DAY(LAST_SALVAGE_PAYMENT_DT) AS MONTH_END_DT
		,NULL AS STD_COV_CTGY_DC
        /*,AVG("Max ACV Pre-TTL Accepted") AS AVG_MAX_ACV
		,SUM("Max ACV Pre-TTL Accepted") AS MAX_ACV
		,SUM(GROSS_SALVAGE) AS GROSS_SALVAGE
		,SUM(COMBINED_SALVAGE_EXPENSE) AS COMBINED_SALVAGE_EXPENSE*/
	FROM COMB_PAYMENTS_atty AS PAY
	WHERE LAST_SALVAGE_PAYMENT_DT >= '2022-01-01'
		AND (
			COMBINED_SALVAGE_EXPENSE != 0
			OR GROSS_SALVAGE != 0
			)
	GROUP BY ALL
	)
/*Volume and Close Ratio metrics*/
, CLOSE_RATIO_atty AS (    
    SELECT 
       
       DATE(EXPOSURE.FACT_EFFECTIVE_TS) + CAST(ABS(EXTRACT(DOW FROM DATE(EXPOSURE.FACT_EFFECTIVE_TS)) - 6) AS INT) AS END_OF_WEEK_DT
        , LAST_DAY(EXPOSURE.FACT_EFFECTIVE_TS) AS MONTH_END_DT
        , LOSS.CAT_IND
        , LOSS.LOSS_CAU_DC
        , EXPOSURE.CLM_GRP_LEV_5_DC
        , LOSS.LOSS_LOC_CD
        , LOSS.LOSS_DOM_FGN_LOC_DC
        , CASE WHEN LOSS.PNC_LINE_OF_BUS_DC NOT IN ('FLD', 'WIN') THEN 'NO' ELSE 'YES' END AS FLOOD_WIND_LOB_IND
       
    FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE EXPOSURE
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON EXPOSURE.PNC_LOSS_SK = LOSS.PNC_LOSS_SK
    WHERE 
        DATE(EXPOSURE.FACT_EFFECTIVE_TS) >= '2021-01-01' 
        AND LOSS.CUR_VER_IND = 'Y'
        AND LOSS.PNC_LINE_OF_BUS_DC IN ('PERSONAL AUTO')
    --GROUP BY 1,2,3,4,5,6,7,8,9
)
, CLOSE_RATIO_METRIC AS (
    SELECT
        END_OF_WEEK_DT AS MONTH_END_DT
        , CLM_GRP_LEV_5_DC AS STD_COV_CTGY_DC
    FROM CLOSE_RATIO_atty
    GROUP BY 1,2
)
/*Non-Driveable % of FCWP*/
, EXP_ATTY AS (
    SELECT 
		XPO_OWN_EMP_NR
		, PNC_LOSS_SK
		, LOSS_EXPOSURE_SK
		, LOSS_EXPOSURE_VER_SK
		, LOSS_VER_SK
		, LOSS_PARTY_SK
        , LOSS_DAMAGED_SUBJECT_SK
		, CLM_GRP_LEV_5_DC
		, FACT_EFFECTIVE_DT
        , FACT_EFFECTIVE_TS
		, XPO_ORIGL_CLS_DT
		, XPO_ORIGL_OPEN_DT
        , XPO_STAT_DC
        , XPO_HNDL_STAT_DC
		, LAST_DAY(FACT_EFFECTIVE_DT) AS MO_END_DT
		, IFF(XPO_REOP_TS = '1800-01-01', XPO_ORIGL_OPEN_TS, XPO_REOP_TS) AS XPO_LTST_OPEN_TS
		, IFF(XPO_RECL_TS = '1800-01-01', XPO_ORIGL_CLS_TS, XPO_RECL_TS) AS XPO_LTST_CLOSE_TS
		, XPO_RECL_DT
		, XPO_ORIGL_CLS_QTY
		, XPO_RECL_QTY
        , XPO_FCWP_QTY
	FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE 
	WHERE 
        (XPO_ORIGL_CLS_QTY = 1 OR XPO_RECL_QTY = 1)
        AND XPO_ORIGL_CLS_DT >= DATE (YEAR(DATE(CURRENT_DATE())) - 4 || '-01-01')
)
, EXP_CLOSEWITHPAY_ATTY AS (
	SELECT 
       EXP.XPO_OWN_EMP_NR
		, EXP.PNC_LOSS_SK
		, EXP.LOSS_EXPOSURE_SK
		, EXP.LOSS_EXPOSURE_VER_SK
		, EXP.LOSS_VER_SK
		, EXP.LOSS_PARTY_SK
        , EXP.LOSS_DAMAGED_SUBJECT_SK
		, EXP.CLM_GRP_LEV_5_DC
		, EXP.FACT_EFFECTIVE_DT
        , EXP.FACT_EFFECTIVE_TS
		, EXP.XPO_ORIGL_CLS_DT
		, EXP.XPO_ORIGL_OPEN_DT
        , EXP.XPO_STAT_DC
        , EXP.XPO_HNDL_STAT_DC
        , EXP.XPO_FCWP_QTY
		, LAST_DAY(EXP.FACT_EFFECTIVE_DT) AS MO_END_DT
		, MAX(EXP.XPO_ORIGL_CLS_QTY) AS XPO_ORIGL_CLS_QTY
		, MAX(EXP.XPO_RECL_QTY) AS XPO_RECL_QTY
		, IFF(SUM(NVL(ALLOCATION.ALLOC_STD_INDM_AMT, 0)) > 0, MAX(EXP.XPO_ORIGL_CLS_QTY + EXP.XPO_RECL_QTY), 0) AS XPO_CWP_QTY
		, SUM(NVL(ALLOCATION.ALLOC_STD_INDM_AMT, 0)) AS INDM_SINCE_LAST_OPEN_AMT
	FROM EXP_ATTY EXP
	    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION ALLOCATION ON (EXP.LOSS_EXPOSURE_SK = ALLOCATION.LOSS_EXPOSURE_SK 
            AND ALLOCATION.FACT_EFFECTIVE_TS BETWEEN EXP.XPO_LTST_OPEN_TS AND EXP.FACT_EFFECTIVE_TS)
	GROUP BY 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
)

, FCWP_ATTY AS (
	SELECT
        PNC_LOSS_SK
        ,LOSS_DAMAGED_SUBJECT_SK
        ,CLM_GRP_LEV_5_DC
		, FACT_EFFECTIVE_DT AS FCWP_DT
        , XPO_ORIGL_CLS_DT
        , IFF(ROW_NUMBER() OVER (PARTITION BY LOSS_EXPOSURE_SK, XPO_CWP_QTY ORDER BY FACT_EFFECTIVE_TS) = 1, XPO_CWP_QTY, 0) AS XPO_FCWP_QTY_1 
	FROM EXP_CLOSEWITHPAY_ATTY
)
, NONDRIVEABLE_FCWP_METRIC AS (
    SELECT 
	    FCWP.CLM_GRP_LEV_5_DC AS STD_COV_CTGY_DC,
	   LAST_DAY(FCWP.FCWP_DT) AS MONTH_END_DT
        
    FROM FCWP_ATTY FCWP
        INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON FCWP.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y'
	    --LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY POLICY ON LOSS.LOSS_POLICY_VER_SK = POLICY.LOSS_POLICY_VER_SK
	    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_DAMAGED_SUBJECT DAMAGED_SUBJECT ON DAMAGED_SUBJECT.LOSS_DAMAGED_SUBJECT_SK = FCWP.LOSS_DAMAGED_SUBJECT_SK AND DAMAGED_SUBJECT.CUR_VER_IND = 'Y'
	    --LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PARTY PARTY ON PARTY.LOSS_PARTY_SK = FCWP.LOSS_PARTY_SK AND PARTY.CUR_VER_IND = 'Y'
    WHERE 
        FCWP.XPO_FCWP_QTY_1 = 1 
        AND LOSS.PNC_LINE_OF_BUS_DC IN ('PERSONAL AUTO')
        AND DAMAGED_SUBJECT.AUTO_CONF_TOT_LOSS_IND = 'N'
        AND FCWP.XPO_ORIGL_CLS_DT >= '2021-01-01'
    --GROUP BY 1,2
)
, FINAL_ATTY AS (
    SELECT
    ATTORNEY_AT_OPEN_METRIC.STD_COV_CTGY_DC,
        COALESCE(ATTORNEY_AT_OPEN_METRIC.MONTH_END_DT, LOST_TO_ATTORNEY_METRIC.MONTH_END_DT, 
           COMBINED_ATTORNEY_REP_RATE_METRIC.MONTH_END_DT, ACV_METRIC.MONTH_END_DT, CLOSE_RATIO_METRIC.MONTH_END_DT, NONDRIVEABLE_FCWP_METRIC.MONTH_END_DT) 
            AS MONTH_END_DT
       , NVL(ATTY_REP_30DAYS_COMBINED, 0) AS ATTY_REP_30DAYS_COMBINED----Keep
       , NVL(ORIG_OPEN_FOR_COMBINED_ATTORNEY_METRIC, 0) AS ORIG_OPEN_FOR_COMBINED_ATTORNEY_METRIC---Keep
       
       
    FROM ATTORNEY_AT_OPEN_METRIC
        
        FULL JOIN LOST_TO_ATTORNEY_METRIC ON 
            ATTORNEY_AT_OPEN_METRIC.MONTH_END_DT = LOST_TO_ATTORNEY_METRIC.MONTH_END_DT
            AND ATTORNEY_AT_OPEN_METRIC.STD_COV_CTGY_DC = LOST_TO_ATTORNEY_METRIC.STD_COV_CTGY_DC
        
        
        FULL JOIN COMBINED_ATTORNEY_REP_RATE_METRIC ON 
            ATTORNEY_AT_OPEN_METRIC.MONTH_END_DT = COMBINED_ATTORNEY_REP_RATE_METRIC.MONTH_END_DT
            AND ATTORNEY_AT_OPEN_METRIC.STD_COV_CTGY_DC = COMBINED_ATTORNEY_REP_RATE_METRIC.STD_COV_CTGY_DC
        FULL JOIN ACV_METRIC ON 
            ATTORNEY_AT_OPEN_METRIC.MONTH_END_DT = ACV_METRIC.MONTH_END_DT
            AND ATTORNEY_AT_OPEN_METRIC.STD_COV_CTGY_DC = ACV_METRIC.STD_COV_CTGY_DC
        FULL JOIN CLOSE_RATIO_METRIC ON 
            ATTORNEY_AT_OPEN_METRIC.MONTH_END_DT = CLOSE_RATIO_METRIC.MONTH_END_DT
            AND ATTORNEY_AT_OPEN_METRIC.STD_COV_CTGY_DC = CLOSE_RATIO_METRIC.STD_COV_CTGY_DC
        FULL JOIN NONDRIVEABLE_FCWP_METRIC ON 
            ATTORNEY_AT_OPEN_METRIC.MONTH_END_DT = NONDRIVEABLE_FCWP_METRIC.MONTH_END_DT
            AND ATTORNEY_AT_OPEN_METRIC.STD_COV_CTGY_DC = NONDRIVEABLE_FCWP_METRIC.STD_COV_CTGY_DC
)

--SELECT * FROM FINAL

,daily_data_ATTY AS (
    -- Step 1: Select the raw daily data, filtering for the necessary date range.
    -- We get the last 25 months to ensure we have data for the YoY comparison.
    SELECT
        MONTH_END_DT,
        ATTY_REP_30DAYS_COMBINED,
        ORIG_OPEN_FOR_COMBINED_ATTORNEY_METRIC----keep
    FROM FINAL_ATTY
    WHERE MONTH_END_DT >= DATE_TRUNC('month', DATEADD(month, -25, CURRENT_DATE()))
     AND STD_COV_CTGY_DC = 'BI'
)
--select * from daily_data

,monthly_aggregated_ATTY AS (
    -- Step 2: Aggregate the daily data into monthly totals for the numerator and denominator.
    SELECT
        DATE_TRUNC('month', MONTH_END_DT) AS report_month,
        SUM(ATTY_REP_30DAYS_COMBINED) AS monthly_sum_atty_rep,
        SUM(ORIG_OPEN_FOR_COMBINED_ATTORNEY_METRIC) AS monthly_sum_orig_open
    FROM daily_data_ATTY
    GROUP BY 1
),
time_series_metrics_ATTY AS (
    -- Step 3: Use window functions on the clean monthly data to get the components for each time period.
    SELECT
        report_month,
        monthly_sum_atty_rep,
        monthly_sum_orig_open,
        -- --- MTD Components (Previous Month) ---
        LAG(monthly_sum_atty_rep, 1) OVER (ORDER BY report_month) AS prev_month_sum_atty,
        LAG(monthly_sum_orig_open, 1) OVER (ORDER BY report_month) AS prev_month_sum_open,
        
        -- --- YoY Components (Same Month Last Year) ---
        LAG(monthly_sum_atty_rep, 12, 0) OVER (ORDER BY report_month) AS prev_year_sum_atty,
        LAG(monthly_sum_orig_open, 12, 0) OVER (ORDER BY report_month) AS prev_year_sum_open,
        -- --- YTD Components (Running sum that resets every January 1st) ---
        SUM(monthly_sum_atty_rep) OVER (PARTITION BY YEAR(report_month) ORDER BY report_month) AS ytd_sum_atty,
        SUM(monthly_sum_orig_open) OVER (PARTITION BY YEAR(report_month) ORDER BY report_month) AS ytd_sum_open
    FROM monthly_aggregated_ATTY
)
-- Final Step: Calculate the final rates and changes, and filter for the single latest month.
----ATTY will always be month behind as the current date is month ahead
,Atty_Final_CTE as (
SELECT
    report_month,
    -- 1. MTD (Current Month's Weighted Attorney Rep Rate)
    (monthly_sum_atty_rep / NULLIF(monthly_sum_orig_open, 0)) * 100 AS MTD_Atty_Rep_Rate,
    -- 2. MoM Change (Percentage point difference from last month's rate)
    --Lag(MTD_Atty_Rep_Rate,1) OVER (ORDER BY Report_Month) as Pre_Mon_Atty_rep,
    ( MTD_Atty_Rep_Rate - ((prev_month_sum_atty / NULLIF(prev_month_sum_open, 0)) * 100) ) AS MoM_Change,
    -- 3. YoY Change (Percentage point difference from same month last year's rate)
    --Lag(MTD_Atty_Rep_Rate,12) OVER (ORDER BY Report_Month) as Pre_Yr_Atty_rep,
    ( MTD_Atty_Rep_Rate - ((prev_year_sum_atty / NULLIF(prev_year_sum_open, 0)) * 100) ) AS YoY_Change,
    -- 4. YTD (Year-to-Date Weighted Attorney Rep Rate)
    (ytd_sum_atty / NULLIF(ytd_sum_open, 0)) * 100 AS YTD_Atty_Rep_Rate
    --AVG(MTD_Atty_Rep_Rate) OVER (PARTITION BY YEAR(Report_Month)ORDER BY Report_Month
       --     ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS YTD_Atty_Rep_Rate
FROM time_series_metrics_ATTY
where report_month = DATE_TRUNC('month',current_date())
-- Use QUALIFY to get only the single most recent month's data
QUALIFY ROW_NUMBER() OVER (ORDER BY report_month DESC) =1
)
--select * from Atty_Final_CTE


-------------------------------------------Rental days metric ---------------------------------------
,rental_asgmt_RD
as (
    select servicerequestid
        , rentalpickupdate as rentalpickupdate_ra
        , rentalreturndate as rentalreturndate_ra
        , billingstartdate as billingstartdate_ra
        , billingenddate as billingenddate_ra
        , dailyrate
        , retired
        , secondaryrental
        , stopchargedate
    from ppncsrc.clm_cc.ccx_rentalassignment_ext
    where 1 = 1 qualify row_number() over (
            partition by servicerequestid order by to_number(gwcbi___seqval_hex, lpad('', 38, 'X')) desc
            ) = 1
    )
    , rental_line_itm_data_RD
as (
    select rli.id as rnt_line_id
        , rli.svcreqsinvlineitemid
        , rli.rentalsubcategory
        , rli.totalrentaldays
        , rli.billingstartdate
        , rli.billingenddate
        , rli.rentaldailybilledrate
        , rli.authorizeddaysusaapaid
        , rli.unitprice
        , rli.unitofmeasure
    from ppncsrc.clm_cc.ccx_rentallineitem_ext rli qualify row_number() over (
            partition by rli.publicid order by to_number(gwcbi___seqval_hex, lpad('', 38, 'X')) desc
            ) = 1
    )
    , cc_exp_RD
as (
    select e.*
        , bha.name as exp_name
        , case 
            when bha.name = 'RR'
                then 1
            when bha.name = 'PD'
                then 2
            when bha.name = 'UMPD'
                then 3
            else 99
            end as cov_rank
        , bha.name
        , bha.description
    from ppncsrc.clm_cc.cc_exposure e
    inner join ppncsrc.clm_cc.cctl_behavesas_ext bha
        on bha.id = e.behavesas_ext qualify row_number() over (
                partition by e.publicid order by to_number(e.gwcbi___seqval_hex, lpad('', 38, 'X')) desc
                ) = 1
    )
    , serv_req_data_RD
as (
    select serv_req.id as sr_id
        , clm.claimnumber
        , clm.publicid as clm_pid
        , serv_req.claimid
        , serv_req.incidentgwid
        , serv_req.publicid as sr_pid
        -- add service request create info
        , serv_req.createtime as sr_create_ts
        , user.emp_nr as sr_create_emp_nr
        , srp.name as serv_req_status
        , incident.publicid as incident_id
        , cc_exp.publicid as exposure_id
        , cc_exp.name as exp_name
        , cc_exp.description
    from (
        select sr.*
        from ppncsrc.clm_cc.cc_servicerequest sr
        inner join ppncsrc.clm_cc.cctl_servicereqcategory_ext src
        on src.id = sr.category_ext
        where 1=1
        and src.description = 'Car Rental'
        qualify row_number() over (
                partition by sr.publicid order by to_number(sr.gwcbi___seqval_hex, lpad('', 38, 'X')) desc
                ) = 1
        ) serv_req
    -- add create user: 2026/08/03
    left join (
        select usr.id as user_id
            , usr.vacationstatus
            , iff(usr.systemusertype is null, cnt.employeenumber, 'SYSTEM') as emp_nr
            , usr.contactid
        from ppncsrc.clm_cc.cc_user usr
        inner join ppncsrc.clm_cc.cc_contact cnt on (usr.contactid = cnt.id)
        where 1 = 1
            and employeenumber is not null
            and (
                usr.BEANVERSION
                , usr.ID
                ) in (
                select MAX(cc_user.BEANVERSION)
                    , cc_user.ID
                from ppncsrc.clm_cc.cc_user
                group by cc_user.ID
                )
            and (
                cnt.BEANVERSION
                , cnt.ID
                ) in (
                select MAX(cc_contact.BEANVERSION)
                    , cc_contact.ID
                from ppncsrc.clm_cc.cc_contact
                group by cc_contact.ID
                )
    ) as user
        on user.user_id = serv_req.createuserid
    inner join ppncsrc.clm_cc.cctl_servicerequestprogress srp
        on srp.id = serv_req.progress
    -- incident
    left join (
        select *
        from ppncsrc.clm_cc.cc_incident i qualify row_number() over (
                partition by publicid order by to_number(gwcbi___seqval_hex, lpad('', 38, 'X')) desc
                ) = 1
        ) incident
        on incident.id = coalesce(serv_req.incidentgwid, serv_req.incidentid)
    -- exposure
    left join cc_exp_RD cc_exp
        on cc_exp.incidentid = incident.id
    left join (
        select distinct id as claimid
            , claimnumber
            , publicid
        from ppncsrc.clm_cc.cc_claim
        where state not in (
                0
                , 1
                )
        ) clm
        on clm.claimid = serv_req.claimid
    where 1 = 1 qualify row_number() over (
            partition by serv_req.id order by cov_rank
            ) = 1
    )
    , serv_req_stmnt_data
as (
    select srt.id as statement_id
        , srl.id as sr_line_id
        , srt.statementcreationtime
        , srt.referencenumber
        , srt.servicerequestid
        , srl.servicestartdate_ext
        , srl.serviceenddate_ext
        , stat.name as lte_inv_status
    from ppncsrc.clm_cc.cc_servicerequeststatement srt
    left join ppncsrc.clm_cc.cc_servicereqstatementline srl
        on srt.id = srl.servicerequeststatement
    left join ppncsrc.clm_cc.cctl_servicereqinvoicestatus stat
        on stat.id = srt.invoicestatus
    left join ppncsrc.clm_cc.cctl_lineitemsubtype_ext st
        on st.id = srl.subtype_ext
    left join ppncsrc.clm_cc.cctl_lineitemtype_ext lt
        on lt.id = srl.type_ext
    left join ppncsrc.clm_cc.cctl_invoicecategory_ext ic
        on ic.id = srl.svcinvoicecategory_ext
    left join ppncsrc.clm_cc.cctl_invoicetype_ext it
        on it.id = srt.invoicetype_ext
            and it.typecode = 'rent'
    where lte_inv_status != 'Rejected' qualify row_number() over (
            partition by srl.id order by to_number(srt.gwcbi___seqval_hex, lpad('', 38, 'X')) desc
            ) = 1
    )
 

    , bill_serv_days
as (
    select srd.claimnumber
                                , srd.clm_pid
                                , srd.sr_id
        , srd.sr_pid
        , srsd.statement_id
        , srd.incident_id
        , srd.exposure_id
        , srsd.referencenumber
        , srsd.statementcreationtime
        , srsd.lte_inv_status
        , srd.serv_req_status
        , srd.sr_create_emp_nr -- add create user info
        , min(ra.rentalpickupdate_ra) as rentalpickupdate_ra
        , max(ra.rentalreturndate_ra) as rentalreturndate_ra
        , min(ra.billingstartdate_ra) as billingstartdate_ra
        , max(ra.billingenddate_ra) as billingenddate_ra
        , min(srsd.servicestartdate_ext) as servicestartdate_ext
        , max(srsd.serviceenddate_ext) as serviceenddate_ext
        , min(srd.sr_create_ts) as sr_create_ts -- add create user time
        , min(iff(rlid.billingstartdate < servicestartdate_ext, rlid.billingstartdate, servicestartdate_ext)) as initial_rental_start_dt
        , max(iff(rlid.billingenddate > serviceenddate_ext, rlid.billingenddate, serviceenddate_ext)) as latest_rental_end_dt
        , max(rlid.totalrentaldays) as totalrentaldays
        , min(rlid.billingstartdate) as billingstartdate
        , max(rlid.billingenddate) as billingenddate
        , max(rlid.authorizeddaysusaapaid) as authorizeddaysusaapaid
        , max(rlid.unitprice) as unitprice
        , max(secondaryrental) as secondary_rental_ind
        , max(stopchargedate) as stop_charge_dt
    from serv_req_data_RD srd
    inner join rental_asgmt_RD ra
                                on ra.servicerequestid = srd.sr_id
    left join serv_req_stmnt_data srsd
                                on srsd.servicerequestid = srd.sr_id
    left join rental_line_itm_data_RD rlid
        on rlid.svcreqsinvlineitemid = srsd.sr_line_id
    where 1 = 1
        and upper(srd.serv_req_status) != 'CANCELED'
    group by all --Snowflake allows this to be used in lieu of listing numbers 1-10
)

,Rental_Calc as (
select l.pnc_loss_sk
    , l.ni_mbr_nr
    , l.loss_rpt_seq_nr
    , l.fnol_dt
    , l.fnol_ts
    , l.loss_dt
    , l.loss_loc_cd
    , l.loss_loc_dc
    , cpol.bas_loc_cd as base_loc_cd
    , cpol.bas_loc_dc as base_loc_dc
    , l.cat_ind
    , l.cntc_meth_dc
    , l.loss_cau_cd
    , l.loss_cau_dc
    , l.loss_cau_subtyp_dc
    , le_cur.loss_exposure_sk
    , le_cur.clm_grp_lev_5_dc
    , lds.loss_damaged_subject_seq_nr
    , lds.own_type_dc
    , lds.prob_tot_loss_ind
    , lds.auto_conf_tot_loss_ind
    , lds.veh_drv_ind
    , lds.veh_yr_nr
    , lds.veh_type_dc
    , lds.veh_make_dc
    , lds.veh_mdl_dc
    , lds.vin_nr
    , lds.init_est_recv_moi_ctg_dc
    , lds.lte_est_recv_moi_ctg_dc
    , lds.tot_loss_stlm_extd_dt
    , lds.tot_loss_stlm_acpt_dt
    , lds.tot_loss_asgmt_dt
    -- bill serv days
    , bsd.serv_req_status
    , bsd.lte_inv_status
    , bsd.statementcreationtime
    -- add service creation data, 2026/08/01
    , bsd.sr_create_emp_nr
    , bsd.sr_create_ts
    , iff(bsd.sr_create_emp_nr = 'SYSTEM', 'Y', 'N') as sr_system_created_ind
    , nvl(bsd.referencenumber, 'N/A') as referencenumber
    , bsd.rentalpickupdate_ra
    , bsd.rentalreturndate_ra
    , bsd.billingstartdate_ra
    , bsd.billingenddate_ra
    , bsd.servicestartdate_ext
    , bsd.serviceenddate_ext
    , bsd.initial_rental_start_dt
    , bsd.latest_rental_end_dt
    , bsd.totalrentaldays
    , bsd.billingstartdate
    , bsd.billingenddate
    , iff((
            (bsd.referencenumber is null)
            and (upper(bsd.serv_req_status) = 'IN PROGRESS')
            and (bsd.rentalpickupdate_ra is not null)
            ), 'Y', 'N') as rental_pending_ind
    , iff((rental_pending_ind = 'Y'), datediff('day', bsd.rentalpickupdate_ra, current_date ()) + 1, null) as pending_rental_days
    -- stop charge date and secondary rental
    , bsd.secondary_rental_ind
    , bsd.stop_charge_dt
    
from ppnccwh.cwh_claims.cv_loss l
-- primary claim handler (PCH) user group information
left join ppnccwh.cwh_claims.cv_claim_user_group usr_grp
    on l.pri_clm_hnd_usr_grp_sk = usr_grp.usr_grp_sk
    and l.fact_effective_ts between usr_grp.fact_effective_ts and usr_grp.fact_effective_end_ts
-- claim policy info to get base state
inner join ppnccwh.cwh_claims.cv_loss_policy lpol
    on lpol.loss_policy_ver_sk = l.loss_policy_ver_sk
left join ppnccwh.cwh_policy.cv_auto_policy cpol
    on cpol.pnc_policy_ver_sk = lpol.pnc_policy_ver_sk
-- le joins - get current and initial version to get exposure action agents
left join ppnccwh.cwh_claims.cv_loss_exposure le_cur
    on le_cur.pnc_loss_sk = l.pnc_loss_sk
        and le_cur.cur_ver_ind = 'Y'        
left join ppnccwh.cwh_claims.cv_loss_exposure le_init
    on le_cur.loss_exposure_sk = le_init.loss_exposure_sk
        and le_init.init_ver_ind = 'Y'
-- lds joins
left join ppnccwh.cwh_claims.cv_loss_damaged_subject lds
    on lds.loss_damaged_subject_sk = le_cur.loss_damaged_subject_sk
        and lds.cur_ver_ind = 'Y'
-- bill serv days join
left join ppnccwh.cwh_keys.sk_loss_damaged_subject s_key
    on lds.loss_damaged_subject_sk = s_key.loss_damaged_subject_sk
left join ppnccwh.cwh_keys.sk_loss_exposure e_key
    on le_cur.loss_exposure_sk = e_key.loss_exposure_sk
inner join bill_serv_days as bsd
    on s_key.cc_incident_publicid = bsd.incident_id
        and e_key.cc_exposure_publicid = bsd.exposure_id
-- loss provider joins
left join ppnccwh.cwh_claims.cv_loss_provider lpv_init
    on lpv_init.loss_provider_ver_sk = lds.init_est_recv_los_prov_ver_sk
left join ppnccwh.cwh_claims.cv_loss_provider lpv_lte
    on lpv_lte.loss_provider_ver_sk = lds.lte_est_recv_los_prov_ver_sk


-- worker info
left join "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" xpo_act_agt_cur
    on xpo_act_agt_cur.worker_party_id = le_cur.xpo_act_agt_emp_nr
        and xpo_act_agt_cur.current_record_ind = 'Y'
left join "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" xpo_act_agt_init
    on xpo_act_agt_init.worker_party_id = le_init.xpo_act_agt_emp_nr
        and xpo_act_agt_init.current_record_ind = 'Y'
left join "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" pri_clm_hnd
    on pri_clm_hnd.worker_party_id = l.pri_clm_hnd_emp_nr
        and pri_clm_hnd.current_record_ind = 'Y'
//adding in xpo owner
left join "IPENTPNCENTERPRISE"."ENTHR_TO_ALL"."SV_M_CWF_DM_WORKER_RPT" xpo_ownr_emp
    on xpo_ownr_emp.worker_party_id = le_cur.XPO_OWN_EMP_NR
        and xpo_ownr_emp.current_record_ind = 'Y'
//adding in xpo grp
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_CLAIM_USER_GROUP xpo_owner_usr_grp ON le_cur.XPO_OWNR_USR_GRP_SK = xpo_owner_usr_grp.USR_GRP_SK 
     AND le_cur.FACT_EFFECTIVE_TS BETWEEN xpo_owner_usr_grp.FACT_EFFECTIVE_TS AND xpo_owner_usr_grp.FACT_EFFECTIVE_END_TS

where 1 = 1
    and l.cur_ver_ind = 'Y'
        and l.fnol_dt >= '2022-01-01'
    and l.loss_dom_fgn_loc_dc = 'STATE SIDE'
    -- and is_m1 = 'Y'
    -- and length(pinf.pnc_coverage_ver_sk) > 20
)

-------------------------------------------------------------------------------
,Monthly_Agg_Dates_RD AS (
    -- Step 1: Clean the source data, filter out NULLs and define date filters
    SELECT
        DATE(statementcreationtime) AS RentalDay_Date,
        billingstartdate_ra,
        billingenddate_ra
    FROM
        Rental_Calc
    WHERE
        statementcreationtime IS NOT NULL
        AND billingstartdate_ra IS NOT NULL
        AND billingenddate_ra IS NOT NULL
        AND statementcreationtime >= '2025-01-01'
),
Rental_Day_Calc_RD AS (
    -- Step 2: Calculate the billed days for each individual record (No aggregations)
    SELECT
        RentalDay_Date,
        DATEDIFF('day', billingstartdate_ra, billingenddate_ra) + 1 AS Billed_rental_days
    FROM
        Monthly_Agg_Dates_RD
),
Monthly_Avg_RD AS (
    -- Step 3: Aggregate to Monthly sum of days and total record counts
    SELECT
        DATE_TRUNC('MONTH', RentalDay_Date) AS Report_Month,
        SUM(Billed_rental_days) AS monthly_sum_days,
        COUNT(*) AS monthly_record_count
    FROM
        Rental_Day_Calc_RD
    GROUP BY 1
),

Time_Series_Metrics_RD AS (
    -- Step 4: Apply window functions on the clean Monthly sums and counts
    SELECT
        Report_Month,
        monthly_sum_days,
        monthly_record_count,
        -- --- MoM Components (1 Month Back) ---
        LAG(monthly_sum_days, 1) OVER (ORDER BY Report_Month) AS prev_month_sum_days,
        LAG(monthly_record_count, 1) OVER (ORDER BY Report_Month) AS prev_month_record_count,
        -- --- YoY Components (12 Months Back) ---
        LAG(monthly_sum_days, 12) OVER (ORDER BY Report_Month) AS prev_year_sum_days,
        LAG(monthly_record_count, 12) OVER (ORDER BY Report_Month) AS prev_year_record_count,
        -- --- YTD Components (Resets on Jan 1st of each calendar year) ---
        SUM(monthly_sum_days) OVER (
            PARTITION BY YEAR(Report_Month)
            ORDER BY Report_Month
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS ytd_sum_days,
        SUM(monthly_record_count) OVER (
            PARTITION BY YEAR(Report_Month)
            ORDER BY Report_Month
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS ytd_record_count
    FROM
        Monthly_Avg_RD
)
-- Step 5: Compute final weighted averages and filter to the single latest month
,Final_Rental_day_Calc_RD as (
SELECT
    Report_Month,
    -- 1. MTD Average Billed Rental Days (Current Month Average)
    ROUND(monthly_sum_days / NULLIF(monthly_record_count, 0), 1) AS MTD_Avg_Billed_Days,
    
    -- 2. MoM Change (Difference in average days compared to last month)
    LAG(MTD_Avg_Billed_Days,1)OVER (ORDER BY Report_Month) as prev_month_value,
    ROUND(MTD_Avg_Billed_Days-prev_month_value,1) as MoM_Change,
    
    --ROUND( (monthly_sum_days / NULLIF(monthly_record_count, 0))-(prev_month_sum_days / NULLIF(prev_month_record_count, 0)),1 ) AS MoM_Change,
    -- 3. YoY Change (Difference in average days compared to same month last year)

    LAG(MTD_Avg_Billed_Days,12)OVER (ORDER BY Report_Month) as prev_yr_value,
    ROUND(MTD_Avg_Billed_Days-prev_yr_value,1) as YoY_Change,
    --ROUND( (monthly_sum_days / NULLIF(monthly_record_count, 0))-(prev_year_sum_days / NULLIF(prev_year_record_count, 0)),1) AS YoY_Change,
    -- 4. YTD Average Billed Rental Days (Cumulative Weighted Average for the Year)
    ROUND( ytd_sum_days / NULLIF(ytd_record_count, 0),1) AS YTD_Avg_Billed_Days
FROM
    Time_Series_Metrics_RD
-- Filter to only return the single latest month
  QUALIFY ROW_NUMBER() OVER (ORDER BY Report_Month DESC) =1
)
--select * from Final_Rental_day_Calc_RD
-------------------------------------------CYCLE TIME metric -------------------------------------------------
, loss 
as (
    select l.pnc_loss_sk
        ,l.loss_dt
        ,l.fnol_dt
        ,l.fnol_ts
        ,l.ni_mbr_nr
        ,l.loss_rpt_seq_nr
        ,l.fnol_qty
        ,l.cat_ind
        ,l.loss_cau_dc
        ,l.loss_cau_subtyp_dc
        ,l.loss_loc_cd
        ,l.pri_clm_hnd_emp_nr
        ,l.rec_sys_orig_cd
    from PPNCCWH.CWH_CLAIMS.CV_LOSS l
    where 1 =1 
    and l.cur_ver_ind = 'Y'
    and l.loss_open_by_mistake_ind = 'N'
    and l.pnc_line_of_bus_cd = 'AUT'
    and l.loss_dom_fgn_loc_dc = 'STATE SIDE'
    and l.fnol_dt >= '2018-01-01' 
    )
,lds
as (
    select pnc_loss_sk
        ,loss_damaged_subject_sk
        ,loss_damaged_subject_seq_nr
        ,fact_effective_ts
        ,own_type_dc
        ,veh_drv_ind
        ,prob_tot_loss_ind
        ,init_schd_insp_ts
        ,init_est_recv_ts
        ,init_est_recv_moi_ctg_dc
        ,lte_est_recv_moi_ctg_dc
        ,auto_conf_tot_loss_ind
    from PPNCCWH.CWH_CLAIMS.CV_LOSS_DAMAGED_SUBJECT 
    where 1 = 1
    and del_rec_ind = 'N'
    and date(init_est_recv_ts) >= '2022-01-01'
    qualify row_number() over (partition by loss_damaged_subject_sk order by  fact_effective_ts asc) = 1
)
 ,xpo
as (
    select xpo.pnc_loss_sk
        ,xpo.loss_damaged_subject_sk
        ,xpo.loss_exposure_sk
        ,xpo.clm_grp_lev_5_dc
        ,xpo.xpo_own_emp_nr
        ,xpo.xpo_own_unit_mst_nm   
        ,user_group_2.grp_nm 
        ,xpo.fact_effective_end_ts
        ,xpo.fact_effective_ts
    from PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE xpo
    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_CLAIM_USER_GROUP user_group_2 on xpo.xpo_ownr_usr_grp_sk = user_group_2.usr_grp_sk and xpo.fact_effective_ts between user_group_2.fact_effective_ts and user_group_2.fact_effective_end_ts
    where 1 = 1
    and xpo.clm_grp_lev_5_dc in ('COLL', 'COMP X GLASS', 'UMPD', 'UM/UIM', 'PD')

    )
,CycleTime_Calc as (
select loss.pnc_loss_sk
    ,loss.loss_dt
    ,loss.fnol_dt
    ,loss.fnol_ts
    ,loss.ni_mbr_nr
    ,loss.loss_rpt_seq_nr
    ,loss.cat_ind
    ,loss.loss_cau_dc
    ,loss.loss_cau_subtyp_dc
    ,loss.loss_loc_cd
    ,loss.pri_clm_hnd_emp_nr
    ,lds.loss_damaged_subject_sk
    ,lds.loss_damaged_subject_seq_nr
    ,lds.fact_effective_ts
    ,lds.own_type_dc
    ,lds.veh_drv_ind
    ,lds.auto_conf_tot_loss_ind
    ,lds.init_schd_insp_ts
    ,lds.init_est_recv_ts
    ,datediff('day',fnol_ts, lds.init_est_recv_ts) as cycle_time
    ,lds.init_est_recv_moi_ctg_dc
    ,lds.lte_est_recv_moi_ctg_dc
    ,iff(loss.rec_sys_orig_cd = 'CLAIMS-PERS-GWCC', xpo.grp_nm, xpo.xpo_own_unit_mst_nm) as xpo_mst_group_name 
    ,xpo.xpo_own_emp_nr
    ,aa_worker_report.COST_CENTER_L12_TXT
    ,aa_worker_report.COST_CENTER_L11_TXT
    ,aa_worker_report.JOB_TITLE_DC
    ,CASE 
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('PNC Claims Litigation','Claims Litigation','Enterprise Litigation','Claims Litigation Operations') THEN 'Litigation'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Subrogation') THEN 'Subrogation'
        WHEN UPPER(AA_WORKER_REPORT.COST_CENTER_L11_TXT) in ( 'INSIDE OPERATIONS' , 'GLASS AND ROADSIDE') AND UPPER(AA_WORKER_REPORT.COST_CENTER_NM) LIKE ('%GLASS AND ROADSIDE%') THEN 'Glass and Roadside'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Auto Injury') AND UPPER(AA_WORKER_REPORT.COST_CENTER_L12_TXT) ILIKE ANY ('%3P%', '%3RD%') THEN 'Third Party Injury'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Auto Injury') AND UPPER(AA_WORKER_REPORT.COST_CENTER_L12_TXT) ILIKE ANY ('%1P%', '%1ST%') THEN 'First Party Injury'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Auto Injury') THEN 'Third Party Injury'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Auto Non Injury', 'Auto Claims Catastrophe','Claims Auto Express','Claims Auto Core','Claims Auto Complex') THEN 'Auto Non Injury'
        WHEN UPPER(AA_WORKER_REPORT.COST_CENTER_L11_TXT) LIKE 'ATF' THEN 'ATF'
        WHEN AA_WORKER_REPORT.INDIV_FULL_NM = '-' AND UPPER(xpo_mst_group_name) LIKE ('%GLASS%') THEN 'Glass and Roadside'
        WHEN AA_WORKER_REPORT.INDIV_FULL_NM = '-' AND UPPER(xpo_mst_group_name) LIKE ('%ROADSD%') THEN 'Glass and Roadside'
        WHEN UPPER(xpo_mst_group_name) ILIKE ('%Auto CAT Vendor%') THEN 'Auto CAT 3P'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Physical Damage') THEN 'Physical Damage'
        WHEN UPPER(xpo_mst_group_name) = 'DIGITAL LOSS' THEN 'Digital'
        ELSE 'Other' END AS OPERATION
    ,CASE WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') AND AA_WORKER_REPORT.JOB_TITLE_DC ILIKE ('Associate Auto Adjuster%') THEN 'Express Auto'
    	      WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Claims Auto Express') THEN 'Express Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') AND AA_WORKER_REPORT.JOB_TITLE_DC ILIKE ('Auto Adjuster') THEN 'Core Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Claims Auto Core') THEN 'Core Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') AND AA_WORKER_REPORT.JOB_TITLE_DC ILIKE ('Sr. Auto Adjuster') THEN 'Complex Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Claims Auto Complex') THEN 'Complex Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Auto Claims Catastrophe') AND AA_WORKER_REPORT.JOB_TITLE_DC ILIKE ('Sr. Auto Adjuster') THEN 'CAT Complex Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_NM ILIKE ('% OVERNIGHT %') THEN 'Express Auto'
            ELSE OPERATION END AS SEGMENT
    ,COALESCE(AA_WORKER_REPORT.MANAGER_LEVEL_NM, AA_WORKER_REPORT.DIRECTOR_LEVEL_NM, AA_WORKER_REPORT.EXEC_DIRECTOR_LEVEL_NM, AA_WORKER_REPORT.AVP_LEVEL_NM, AA_WORKER_REPORT.VP_LEVEL_NM, AA_WORKER_REPORT.SVP_LEVEL_NM) AS PCH_MANAGER_NM
    ,COALESCE(AA_WORKER_REPORT.DIRECTOR_LEVEL_NM, AA_WORKER_REPORT.EXEC_DIRECTOR_LEVEL_NM, AA_WORKER_REPORT.AVP_LEVEL_NM, AA_WORKER_REPORT.VP_LEVEL_NM, AA_WORKER_REPORT.SVP_LEVEL_NM) AS PCH_DIRECTOR_NM
    ,COALESCE(AA_WORKER_REPORT.EXEC_DIRECTOR_LEVEL_NM, AA_WORKER_REPORT.AVP_LEVEL_NM, AA_WORKER_REPORT.VP_LEVEL_NM, AA_WORKER_REPORT.SVP_LEVEL_NM) AS PCH_ED_NM
    ,COALESCE(AA_WORKER_REPORT.AVP_LEVEL_NM, AA_WORKER_REPORT.VP_LEVEL_NM, AA_WORKER_REPORT.SVP_LEVEL_NM) AS PCH_AVP_NM 
    ,COALESCE(AA_WORKER_REPORT.VP_LEVEL_NM, AA_WORKER_REPORT.SVP_LEVEL_NM) AS PCH_VP_NM
from loss
inner join lds on loss.pnc_loss_sk = lds.pnc_loss_sk
left join xpo on lds.loss_damaged_subject_sk = xpo.loss_damaged_subject_sk and lds.init_est_recv_ts between xpo.fact_effective_ts and xpo.fact_effective_end_ts
LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT aa_worker_report ON upper(right(xpo.xpo_own_emp_nr, 5)) = aa_worker_report.worker_party_id  AND DATE(lds.init_est_recv_ts) >= DATE(aa_worker_report.VALID_FROM_TS) AND DATE(lds.init_est_recv_ts) < DATE(aa_worker_report.VALID_TO_TS) ---historical
qualify row_number() over (partition by xpo.loss_damaged_subject_sk order by  xpo.fact_effective_ts desc) = 1
)

------------------------------------------------------------------------
,Monthly_Aggregates_CT AS (
    -- Step 1: Correctly aggregate the total cycle time and record count for each month.
    SELECT
    DATE_TRUNC('MONTH', DATE(INIT_EST_RECV_TS)) AS Report_Month,
    SUM(cycle_time) AS monthly_sum_cycle_time,
    COUNT(*) AS monthly_record_count
    FROM CycleTime_Calc 
    WHERE
        INIT_EST_RECV_TS IS NOT NULL
        -- Add your other filters here from the screenshot
        AND INIT_EST_RECV_MOI_CTG_DC  NOT IN ('DRIVE IN', 'DRP')
        AND AUTO_CONF_TOT_LOSS_IND = 'N'
        AND SEGMENT IN ('ATF', 'Auto Non Injury', 'Complex Auto', 'Core Auto', 'Express Auto')
        AND PCH_DIRECTOR_NM  NOT IN ('Josh Mitchell')
    GROUP BY 1
),
Time_Series_Metrics_CT AS (
    -- Step 2: Use window functions on the monthly aggregates to get components for each time period.
    SELECT
        Report_Month,
        monthly_sum_cycle_time,
        monthly_record_count,
        -- --- MoM Components (Previous Month) ---
        LAG(monthly_sum_cycle_time, 1, 0) OVER (ORDER BY Report_Month) AS prev_month_sum,
        LAG(monthly_record_count, 1, 0) OVER (ORDER BY Report_Month) AS prev_month_count,
        -- --- YoY Components (Same Month Last Year) ---
        LAG(monthly_sum_cycle_time, 12, 0) OVER (ORDER BY Report_Month) AS prev_year_sum,
        LAG(monthly_record_count, 12, 0) OVER (ORDER BY Report_Month) AS prev_year_count,
        -- --- YTD Components (Running sum that resets every January 1st) ---
        SUM(monthly_sum_cycle_time) OVER (PARTITION BY YEAR(Report_Month) ORDER BY Report_Month) AS ytd_sum,
        SUM(monthly_record_count) OVER (PARTITION BY YEAR(Report_Month) ORDER BY Report_Month) AS ytd_count
    FROM Monthly_Aggregates_CT
)
-- Step 3: Perform the final divisions to get the weighted averages and changes.
,Final_Cycle_Time_Calc as (
SELECT
    Report_Month,
    -- 1. MTD (Current Month's Weighted Average Cycle Time)
    ROUND((monthly_sum_cycle_time / NULLIF(monthly_record_count, 0)),0) AS MTD_Avg_Cycle_Time,
    -- 2. MoM Change (Difference in average days from the previous month)
   ROUND(( MTD_Avg_Cycle_Time - (prev_month_sum / NULLIF(prev_month_count, 0)) ),0) AS MoM_Change,
    -- 3. YoY Change (Difference in average days from the same month last year)
    ROUND(( MTD_Avg_Cycle_Time - (prev_year_sum / NULLIF(prev_year_count, 0)) ),0) AS YoY_Change,
    -- 4. YTD (Year-to-Date Weighted Average Cycle Time)
    ROUND((ytd_sum / NULLIF(ytd_count, 0)),0) AS YTD_Avg_Cycle_Time
FROM Time_Series_Metrics_CT
--ORDER BY Report_Month DESC
QUALIFY ROW_NUMBER() OVER (ORDER BY Report_Month DESC) =1
)
--select * from Final_Cycle_Time_Calc

---------------------------------------------------Salvage metric ----------------------------------------
, LOSS_ITEM_sal
AS (
	SELECT OFFER.PNC_LOSS_SK
		,OFFER.LOSS_DAMAGED_SUBJECT_SK
		,OFFER.LOSS_OFFR_SUBTYP_DC
		,VEHICLE.FINANCIAL_MONTH_END_DT
		,VEHICLE.LOSS_DAMAGED_SUBJECT_SEQ_NR
		,VEHICLE.VIN_NR
		,VEHICLE.REC_SYS_ORIG_DC
		,VEHICLE.VEH_DRV_IND
		,VEHICLE.OWN_TYPE_DC
		,CASE 
			WHEN (
					LOSS_OFFR_STAT_DC = 'ACCEPTED'
					OR LOSS_OFFR_STAT_DC = 'ACCEPTED DIGITALLY'
					)
				THEN 'ACCEPTED'
			ELSE 'NOT ACCEPTED'
			END AS STATUS_DC
		,ROW_NUMBER() OVER (
			PARTITION BY OFFER.PNC_LOSS_SK
			,OFFER.LOSS_DAMAGED_SUBJECT_SK ORDER BY STATUS_DC ASC
				,OFFER.LOSS_OFFR_SEQ_NR DESC NULLS LAST
			) AS LAST_ITEM
		,OFFER.LOSS_OFFR_ACV_PRE_TTL_AMT AS MAX_ACV_ACCEPTED
		,OFFER.LOSS_OFFR_TOLO_STLM_AMT
		,OFFER.LOSS_OFFR_STAT_DC
		,VEHICLE.TOT_LOSS_ASGMT_DT
		,VEHICLE.SALV_ORIGL_OPEN_TS
		,YEAR(CURRENT_DATE) - VEHICLE.VEH_YR_NR AS VEH_AGE
	FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_DAMAGED_SUBJECT AS VEHICLE
	INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_OFFER AS OFFER ON OFFER.PNC_LOSS_SK = VEHICLE.PNC_LOSS_SK
		AND OFFER.LOSS_DAMAGED_SUBJECT_SK = VEHICLE.LOSS_DAMAGED_SUBJECT_SK
	WHERE VEHICLE.CUR_VER_IND = 'Y'
		AND OFFER.LOSS_OFFR_STAT_DC <> 'WITHDRAWN'
		AND OFFER.CUR_VER_IND = 'Y'
		AND OFFER.LOSS_OFFR_TYPE_DC = 'AUTO TOTAL LOSS' QUALIFY LAST_ITEM = 1
	)
	,LCWS_SALVAGE
AS (
	SELECT ALLOCATION.FACT_EFFECTIVE_TS
		,ALLOCATION.PNC_LOSS_SK
		,LOSS.NI_MBR_NR
		,LOSS.LOSS_RPT_SEQ_NR
		,LOSS.LOSS_SYS_ORIG_CD
		,LOSS.SOURCE_SYSTEM
		,LOSS.LOSS_DT
		,LOSS.CAT_IND
		,LOSS.LOSS_LOC_CD
		,LOSS.LOSS_LOC_DC
		,LOSS.LOSS_CAU_DC
		,LOSS.LOSS_DOM_FGN_LOC_DC
		,POL.CO_OF_PLCMNT_NM
		,ALLOCATION.LOSS_DAMAGED_SUBJECT_SK
		,ALLOCATION.ALLOC_RSN_DC
		,ALLOCATION.LOSS_MNTRY_TRANS_TYPE_DC
		,ALLOCATION.LOSS_ALLOCATION_SK
		,ALLOCATION.ALLOC_USD_AMT
		,ALLOCATION.ALLOC_RCVRY_RSN_LEV_2_DC
		,ALLOCATION.ALLOC_GROSS_SALV_RCVRY_AMT
	FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION AS ALLOCATION
	INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS AS LOSS ON ALLOCATION.PNC_LOSS_SK = LOSS.PNC_LOSS_SK
	LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_POLICY POL ON POL.LOSS_POLICY_VER_SK = LOSS.LOSS_POLICY_VER_SK
	WHERE 1=1
		AND LOSS.CUR_VER_IND = 'Y'
		AND LOSS.PNC_LINE_OF_BUS_DC IN (
			'PERSONAL AUTO'
			,'AUT'
			)
		--AND LOSS.LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
		AND ALLOCATION.FACT_EFFECTIVE_DT >= '2020-01-01'
	)
	,COMB_PAYMENTS_sal
AS (
	SELECT SALVAGE.PNC_LOSS_SK
		,SALVAGE.LOSS_DT
		,SALVAGE.NI_MBR_NR AS "Member_Number"
		,SALVAGE.LOSS_RPT_SEQ_NR AS "LR"
		,SALVAGE.LOSS_SYS_ORIG_CD
		,SALVAGE.SOURCE_SYSTEM
		,SALVAGE.LOSS_DAMAGED_SUBJECT_SK
		,SALVAGE.CAT_IND
		,SALVAGE.LOSS_LOC_CD
		,SALVAGE.LOSS_LOC_DC
		,SALVAGE.LOSS_CAU_DC
		,SALVAGE.LOSS_DOM_FGN_LOC_DC
		,SALVAGE.CO_OF_PLCMNT_NM
		,LOSS_ITEM.OWN_TYPE_DC
		,NVL(LOSS_ITEM.MAX_ACV_ACCEPTED, 0) AS "MAX_ACV_PRE_TTL_ACCEPTED"
		,NVL(LOSS_ITEM.LOSS_OFFR_TOLO_STLM_AMT, 0) AS "LOSS_OFFR_TOLO_STLM_AMT"
		,LOSS_ITEM.FINANCIAL_MONTH_END_DT
		,LOSS_ITEM.LOSS_OFFR_SUBTYP_DC
		,LOSS_ITEM.VIN_NR
		,LOSS_ITEM.VEH_AGE
		,LOSS_ITEM.LOSS_DAMAGED_SUBJECT_SEQ_NR
		,LOSS_ITEM.VEH_DRV_IND
		,LOSS_ITEM.TOT_LOSS_ASGMT_DT
		,LOSS_ITEM.SALV_ORIGL_OPEN_TS
		,SUM(IFF(ALLOC_RSN_DC = 'GROSS SALVAGE RECOVERY', ALLOC_USD_AMT, 0)) AS GROSS_SALVAGE
		,MAX(IFF(ALLOC_RSN_DC = 'GROSS SALVAGE RECOVERY', FACT_EFFECTIVE_TS, NULL)) AS GROSS_SALVAGE_LAST_PAYMENT_DATE
		,SUM(IFF(ALLOC_RSN_DC = 'SALVAGE EXP', ALLOC_USD_AMT, 0)) AS SALVAGE_EXPENSE
		,MAX(IFF(ALLOC_RSN_DC = 'SALVAGE EXP', FACT_EFFECTIVE_TS, NULL)) AS SALVAGE_EXPENSE_LAST_PAYMENT_DATE
		,SUM(IFF(ALLOC_RSN_DC = 'INITIAL STORAGE', ALLOC_USD_AMT, 0)) AS INITIAL_STORAGE
		,MAX(IFF(ALLOC_RSN_DC = 'INITIAL STORAGE', FACT_EFFECTIVE_TS, NULL)) AS INITIAL_STORAGE_LAST_PAYMENT_DATE
		,SUM(IFF(ALLOC_RSN_DC = 'INITIAL TOW', ALLOC_USD_AMT, 0)) AS INITIAL_TOW
		,MAX(IFF(ALLOC_RSN_DC = 'INITIAL TOW', FACT_EFFECTIVE_TS, NULL)) AS INITIAL_TOW_LAST_PAYMENT_DATE
		,SUM(IFF(ALLOC_RSN_DC = 'OTHER INITIAL FEES', ALLOC_USD_AMT, 0)) AS OTHER_INITIAL_FEES
		,MAX(IFF(ALLOC_RSN_DC = 'OTHER INITIAL FEES', FACT_EFFECTIVE_TS, NULL)) AS OTHER_INITIAL_FEES_PAYMENT_DATE
		,SUM(IFF(ALLOC_RSN_DC = 'POOL CREDIT (RECOVERY)', ALLOC_USD_AMT, 0)) AS POOL_CREDIT
		,MAX(IFF(ALLOC_RSN_DC = 'POOL CREDIT (RECOVERY)', FACT_EFFECTIVE_TS, NULL)) AS POOL_CREDIT_LAST_PAYMENT_DATE
		,SUM(IFF(ALLOC_RCVRY_RSN_LEV_2_DC = 'COMBINED SALVAGE EXPENSE', ALLOC_USD_AMT, 0)) AS COMBINED_SALVAGE_EXPENSE
		,MAX(IFF(ALLOC_RCVRY_RSN_LEV_2_DC = 'COMBINED SALVAGE EXPENSE', FACT_EFFECTIVE_TS, NULL)) AS COMBINED_SALVAGE_EXPENSE_LAST_PAYMENT_DATE
		,SUM(IFF(ALLOC_RSN_DC IN (
					'INITIAL TOW'
					,'INITIAL STORAGE'
					,'OTHER INITIAL FEES'
					), ALLOC_USD_AMT, 0)) AS FRONT_END_CHARGES
		,MAX(CASE 
				WHEN ALLOC_RSN_DC IN (
						'GROSS SALVAGE RECOVERY'
						,'SALVAGE EXP'
						,'INITIAL STORAGE'
						,'INITIAL TOW'
						,'OTHER INITIAL FEES'
						,'POOL CREDIT (RECOVERY)'
						,'COMBINED SALVAGE EXPENSE'
						)
					THEN FACT_EFFECTIVE_TS
				ELSE NULL
				END) AS LAST_SALVAGE_PAYMENT_DT
		,DATE_TRUNC('MONTH', LAST_SALVAGE_PAYMENT_DT) + INTERVAL '1 MONTH' - INTERVAL '1 DAY' AS AS_OF_MO_END_DT
	FROM LCWS_SALVAGE AS SALVAGE
	INNER JOIN LOSS_ITEM_sal LOSS_ITEM ON LOSS_ITEM.PNC_LOSS_SK = SALVAGE.PNC_LOSS_SK
		AND LOSS_ITEM.LOSS_DAMAGED_SUBJECT_SK = SALVAGE.LOSS_DAMAGED_SUBJECT_SK
	WHERE 1=1
		AND to_char(SALVAGE.LOSS_DT, 'YYYY-MM-DD') >= '2020-01-01'
	GROUP BY ALL
	)
,Final_comb_sal as (
SELECT PAY.PNC_LOSS_SK
	,PAY.LOSS_DT
	,"Member_Number"
	,"LR"
	,PAY.SOURCE_SYSTEM
	,PAY.OWN_TYPE_DC
	,PAY.CAT_IND
	,PAY.LOSS_LOC_CD
	,PAY.LOSS_LOC_DC
 	,PAY.LOSS_DOM_FGN_LOC_DC
	,CASE 
		WHEN LOSS_LOC_CD IN (
				'AK'
				,'AL'
				,'AR'
				,'CT'
				,'HI'
				,'IA'
				,'ID'
				,'IL'
				,'IN'
				,'KS'
				,'KY'
				,'LA'
				,'ME'
				,'MI'
				,'MN'
				,'MO'
				,'MS'
				,'MT'
				,'ND'
				,'NE'
				,'NH'
				,'NJ'
				,'NM'
				,'NV'
				,'OH'
				,'OK'
				,'OR'
				,'PA'
				,'SD'
				,'TN'
				,'UT'
				,'VT'
				,'WI'
				,'WV'
				,'WY'
				)
			THEN 'Non-Focused'
		WHEN LOSS_LOC_CD IN (
				'AZ'
				,'CA'
				,'WA'
				)
			THEN 'West'
		WHEN LOSS_LOC_CD IN (
				'CO'
				,'TX'
				)
			THEN 'Central'
		WHEN LOSS_LOC_CD IN (
				'DC'
				,'DE'
				,'MA'
				,'MD'
				,'NY'
				,'RI'
				,'VA'
				)
			THEN 'North East'
		WHEN LOSS_LOC_CD IN (
				'FL'
				,'GA'
				,'NC'
				,'SC'
				)
			THEN 'South East'
        WHEN PAY.LOSS_DOM_FGN_LOC_DC = 'FOREIGN'
            THEN 'FOREIGN'
		ELSE '-'
		END AS TERRITORY_ALIGNMENT
	,PAY.LOSS_CAU_DC
	,PAY.CO_OF_PLCMNT_NM
	,PAY.LOSS_DAMAGED_SUBJECT_SK
	,PAY.VIN_NR
	,PAY.VEH_AGE
	,PAY.LOSS_DAMAGED_SUBJECT_SEQ_NR
	,PAY.VEH_DRV_IND
	,"MAX_ACV_PRE_TTL_ACCEPTED" AS ACV
	,"LOSS_OFFR_TOLO_STLM_AMT" AS SETTLEMENT_AMOUNT
	,PAY.LOSS_OFFR_SUBTYP_DC
	,PAY.TOT_LOSS_ASGMT_DT
	,PAY.SALV_ORIGL_OPEN_TS
	,PAY.GROSS_SALVAGE_LAST_PAYMENT_DATE
	,PAY.GROSS_SALVAGE * - 1 AS GROSS_SALVAGE
	,PAY.COMBINED_SALVAGE_EXPENSE
	,PAY.COMBINED_SALVAGE_EXPENSE_LAST_PAYMENT_DATE
	,CASE 
		WHEN COMBINED_SALVAGE_EXPENSE > GROSS_SALVAGE * - 1
			THEN 'Y'
		ELSE 'N'
		END AS NET_NEGATIVE
	,PAY.INITIAL_STORAGE
	,PAY.INITIAL_STORAGE_LAST_PAYMENT_DATE
	,PAY.INITIAL_TOW
	,PAY.INITIAL_TOW_LAST_PAYMENT_DATE
	,PAY.OTHER_INITIAL_FEES
	,PAY.OTHER_INITIAL_FEES_PAYMENT_DATE
	,PAY.SALVAGE_EXPENSE
	,PAY.SALVAGE_EXPENSE_LAST_PAYMENT_DATE
	,PAY.FRONT_END_CHARGES
	,AS_OF_MO_END_DT
	,ADD_MONTHS((
			SELECT MAX(AS_OF_MO_END_DT)
			FROM COMB_PAYMENTS_sal
			WHERE AS_OF_MO_END_DT >= LAST_DAY(DATEADD(MONTH, - 3, CURRENT_TIMESTAMP))
			), 0) AS MAX_AS_OF_DT_AVAILABLE
	,CASE 
		WHEN AS_OF_MO_END_DT >= DATEADD(MONTH, - 11, MAX_AS_OF_DT_AVAILABLE)
			AND AS_OF_MO_END_DT <= MAX_AS_OF_DT_AVAILABLE
			THEN '12MM_CURR'
		WHEN AS_OF_MO_END_DT >= DATEADD(MONTH, - 23, MAX_AS_OF_DT_AVAILABLE)
			AND AS_OF_MO_END_DT <= DATEADD(MONTH, - 12, MAX_AS_OF_DT_AVAILABLE)
			THEN '12MM_PRIOR'
		WHEN AS_OF_MO_END_DT <= DATEADD(MONTH, - 24, MAX_AS_OF_DT_AVAILABLE)
			THEN 'N/A'
		ELSE 'UNK'
		END AS TWELVE_MM_RANGE
	,CASE 
		WHEN AS_OF_MO_END_DT = MAX_AS_OF_DT_AVAILABLE
			THEN 'MONTH_CURR'
		WHEN AS_OF_MO_END_DT = DATEADD(MONTH, - 12, MAX_AS_OF_DT_AVAILABLE)
			THEN 'MONTH_PRIOR'
		ELSE 'N/A'
		END AS MONTH_RANGE
	,CASE 
		WHEN AS_OF_MO_END_DT >= TO_DATE(TO_VARCHAR(ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, 0), 'YYYY-01-01'), 'YYYY-MM-DD')
			AND AS_OF_MO_END_DT <= MAX_AS_OF_DT_AVAILABLE
			THEN 'YTD_CURR'
		WHEN AS_OF_MO_END_DT >= DATEADD(MONTH, - 12, TO_DATE(TO_VARCHAR(MAX_AS_OF_DT_AVAILABLE, 'YYYY-01-01'), 'YYYY-MM-DD'))
			AND AS_OF_MO_END_DT <= DATEADD(MONTH, - 12, MAX_AS_OF_DT_AVAILABLE)
			THEN 'YTD_PRIOR'
		ELSE 'N/A'
		END AS YTD_RANGE
FROM COMB_PAYMENTS_sal AS PAY
WHERE 1=1
	AND AS_OF_MO_END_DT >= '2020-01-01'
    )

,MONTHLY_AGG_sal AS (
    SELECT 
        date(as_of_mo_end_dt) as AS_OF_MO_END_DT,

        (sum(GROSS_SALVAGE)-sum(COMBINED_SALVAGE_EXPENSE)) /
        sum(ACV) as Net_Salvage_of_ACV
         
        --(sum(gross_salvage_month_amt)-sum(combined_salvage_expense_month_amt))/sum(acv) as Net_Salvage_of_ACV
    FROM Final_comb_sal
    GROUP BY
        1
       
)
--select * from MONTHLY_AGG

,CALCULATED_METRICS_sal AS (
    SELECT
        (AS_OF_MO_END_DT),
        NET_SALVAGE_OF_ACV,
        avg(Net_Salvage_of_ACV) OVER (PARTITION BY year(AS_OF_MO_END_DT) ORDER BY (AS_OF_MO_END_DT) ) AS YTD_SALVAGE,
        -- Calculate running YTD totals for salvage
       -- avg(Net_Salvage_of_ACV) OVER (PARTITION BY year(AS_OF_MO_END_DT) ORDER BY (AS_OF_MO_END_DT) ) AS YTD_SALVAGE,
        
          -- Calculate MoM prev value
        LAG(Net_Salvage_of_ACV , 1) OVER (ORDER BY (AS_OF_MO_END_DT)) AS MoM_Prev_NetSalvage,
        -- Calculate YoY prev value
        LAG(Net_Salvage_of_ACV , 12) OVER ( ORDER BY (AS_OF_MO_END_DT)) AS YoY_Prev_NetSalvage
       
       
    FROM MONTHLY_AGG_sal 
)


,FINAL_METRICS_sal AS (
    SELECT
        AS_OF_MO_END_DT,
        Net_Salvage_of_ACV,
        MoM_Prev_NetSalvage,
        YoY_Prev_NetSalvage,
        YTD_SALVAGE*100 as YTD_SALVAGE,
        
        ((Net_Salvage_of_ACV - MoM_Prev_NetSalvage)*100) AS MoM_NetSalvage_Change,
        
        ((Net_Salvage_of_ACV - YoY_Prev_NetSalvage) *100) AS YoY_NetSalvage_Change,
        
    FROM CALCULATED_METRICS_sal
)


,Salvage_final_Calculation as (
SELECT
    (AS_OF_MO_END_DT),
    Net_Salvage_of_ACV,
    MoM_Prev_NetSalvage,
        YoY_Prev_NetSalvage,
    round(Net_Salvage_of_ACV *100,1) AS Net_salvage_pct,
    ROUND(MoM_NetSalvage_Change, 1) AS MoMChange,
    ROUND(YoY_NetSalvage_Change, 1) AS YoYChange,
    round(YTD_SALVAGE,2) AS YTD_SALVAGE
FROM FINAL_METRICS_sal
-- Retrieve only the single latest month
QUALIFY ROW_NUMBER() OVER (ORDER BY AS_OF_MO_END_DT DESC) =1
)
--select * from Salvage_final_Calculation
------------------------------------------------Total Loss Ninj metric --------------------------------
, exp_org_open_TL AS (
	SELECT LOSS_CURRENT.cat_ind,
		IFF(SUB.AUTO_CONF_TOT_LOSS_IND IS NULL OR SUB.AUTO_CONF_TOT_LOSS_IND = '-', 'N', SUB.AUTO_CONF_TOT_LOSS_IND) AS AUTO_CONF_TOT_LOSS_IND,
		LOSS_CURRENT.LOSS_DOM_FGN_LOC_DC,
		exp.CLM_GRP_LEV_5_DC,
		exp.xpo_origl_cls_dt AS CLOSE_DT,
		'Orginal_Close' as CLOSE_TYPE_IND
	FROM ppnccwh.cwh_claims.cv_loss_exposure exp
	INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS" LOSS_CURRENT ON exp.PNC_LOSS_SK = LOSS_CURRENT.PNC_LOSS_SK AND LOSS_CURRENT.cur_ver_ind = 'Y'
	LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_DAMAGED_SUBJECT" SUB ON SUB.LOSS_DAMAGED_SUBJECT_SK = exp.LOSS_DAMAGED_SUBJECT_SK AND SUB.CUR_VER_IND = 'Y'
	WHERE (exp.xpo_origl_cls_qty = 1)
		AND LOSS_CURRENT.PNC_LINE_OF_BUS_DC IN ('PERSONAL AUTO', 'AUT')
		AND EXP.xpo_origl_cls_dt >= DATE (year(DATE (CURRENT_DATE ())) - 2 || '-01-01')
	),
exp_TL as (
SELECT 
		exp.CLM_GRP_LEV_5_DC,
		last_day(exp.fact_effective_dt) AS MO_END_DT,
        exp.loss_exposure_sk,
        exp.PNC_LOSS_SK,
        exp.fact_effective_ts,
        exp.fact_effective_dt,
        exp.LOSS_DAMAGED_SUBJECT_SK,
        exp.XPO_ORIGL_CLS_DT,
		iff(exp.xpo_reop_ts = '1800-01-01', exp.xpo_origl_open_ts, exp.xpo_reop_ts) AS xpo_ltst_open_ts,
		iff(exp.xpo_recl_ts = '1800-01-01', exp.xpo_origl_cls_ts, exp.xpo_recl_ts) AS xpo_ltst_close_ts,
		exp.xpo_recl_dt,
		exp.xpo_origl_cls_qty,
		exp.xpo_recl_qty
	FROM ppnccwh.cwh_claims.cv_loss_exposure exp
	WHERE (exp.xpo_origl_cls_qty = 1 OR EXP.xpo_recl_qty = 1)
AND EXP.xpo_origl_cls_dt >= DATE (year(DATE (CURRENT_DATE ())) - 4 || '-01-01')
),
exp_cwp_TL
AS (
	SELECT 
		exp.CLM_GRP_LEV_5_DC,
		exp.MO_END_DT,
        exp.loss_exposure_sk,
        exp.PNC_LOSS_SK,
        exp.fact_effective_ts,
        exp.fact_effective_dt,
        exp.LOSS_DAMAGED_SUBJECT_SK,
        exp.XPO_ORIGL_CLS_DT,
		max(exp.xpo_origl_cls_qty) AS xpo_origl_cls_qty,
		max(exp.xpo_recl_qty) AS xpo_recl_qty,
		iff(sum(nvl(alo.ALLOC_STD_INDM_AMT, 0)) > 0, max(xpo_origl_cls_qty + xpo_recl_qty), 0) AS XPO_CWP_QTY,
		sum(nvl(alo.ALLOC_STD_INDM_AMT, 0)) AS indm_since_last_open_amt
	FROM exp_TL exp
	LEFT JOIN ppnccwh.cwh_claims.cv_loss_allocation alo ON (
			exp.loss_exposure_sk = alo.loss_exposure_sk
			AND alo.fact_effective_ts BETWEEN xpo_ltst_open_ts AND exp.fact_effective_ts
			)
	GROUP BY ALL
	),
fcwp_TL
AS (
	SELECT 
        exp_cwp.PNC_LOSS_SK,
		exp_cwp.CLM_GRP_LEV_5_DC,
		exp_cwp.fact_effective_dt FCWP_DT,
		exp_cwp.XPO_CWP_QTY,
        exp_cwp.LOSS_DAMAGED_SUBJECT_SK,
        exp_cwp.XPO_ORIGL_CLS_DT,
		-- find the first close with pay for a given exposure
		iff(row_number() OVER (
				PARTITION BY exp_cwp.loss_exposure_sk,
				XPO_CWP_QTY ORDER BY exp_cwp.fact_effective_ts
				) = 1, XPO_CWP_QTY, 0) AS XPO_FCWP_QTY
	FROM exp_cwp_TL exp_cwp
	),
exp_fcwp_TL AS (
SELECT 
        LOSS_CURRENT.cat_ind,
		IFF(SUB.AUTO_CONF_TOT_LOSS_IND IS NULL OR SUB.AUTO_CONF_TOT_LOSS_IND = '-', 'N', SUB.AUTO_CONF_TOT_LOSS_IND) AS AUTO_CONF_TOT_LOSS_IND,
		LOSS_CURRENT.LOSS_DOM_FGN_LOC_DC,
		fcwp.CLM_GRP_LEV_5_DC,
		fcwp.FCWP_DT AS CLOSE_DT,
		'FCWP' as CLOSE_TYPE_IND
FROM fcwp_TL fcwp
INNER JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS" LOSS_CURRENT ON fcwp.PNC_LOSS_SK = LOSS_CURRENT.PNC_LOSS_SK AND LOSS_CURRENT.cur_ver_ind = 'Y'
	LEFT JOIN "PPNCCWH"."CWH_CLAIMS"."CV_LOSS_DAMAGED_SUBJECT" SUB ON SUB.LOSS_DAMAGED_SUBJECT_SK = fcwp.LOSS_DAMAGED_SUBJECT_SK AND SUB.CUR_VER_IND = 'Y'
	WHERE fcwp.XPO_FCWP_QTY = 1 
  AND LOSS_CURRENT.PNC_LINE_OF_BUS_DC IN ('PERSONAL AUTO', 'AUT')
		AND fcwp.xpo_origl_cls_dt >= DATE (year(DATE (CURRENT_DATE ())) - 2 || '-01-01')
),
COMB_TL AS (
SELECT * 
FROM exp_org_open_TL
UNION ALL 
SELECT * 
FROM exp_fcwp_TL
	)
,TOTAL_TL as
    (
SELECT 
	COMB.cat_ind,
	COMB.AUTO_CONF_TOT_LOSS_IND,
	COMB.LOSS_DOM_FGN_LOC_DC,
	COMB.CLM_GRP_LEV_5_DC,
	COMB.CLOSE_DT,
    COMB.CLOSE_TYPE_IND,
FROM COMB_TL comb
WHERE COMB.CLOSE_DT >= DATEADD(Month, -13, current_date()))

--select * from total;

,MONTHLY_AGG_TL AS (
    SELECT 
        last_day(date_trunc('month',CLOSE_DT)) as CLOS_DT,
        
       (sum(CASE when CLM_GRP_LEV_5_DC in ('COLL','COMP X GLASS') and CAT_IND='N'  and AUTO_CONF_TOT_LOSS_IND='Y' and LOSS_DOM_FGN_LOC_DC='STATE SIDE' and CLOSE_TYPE_IND='FCWP' then 1 else 0 end)) 
       / 
       (sum(CASE when CLM_GRP_LEV_5_DC in ('COLL','COMP X GLASS') and CAT_IND='N' and LOSS_DOM_FGN_LOC_DC='STATE SIDE' and CLOSE_TYPE_IND='FCWP' then 1 else 0 end)) as Total_loss

    FROM total_TL
    
    GROUP BY
        last_day(date_trunc('month',CLOSE_DT))
)
--select * from MONTHLY_AGG

,CALCULATED_METRICS_TL AS (
    SELECT
        CLOS_DT,
        Total_loss,
        -- Calculate running YTD totals 
        (avg(Total_loss) OVER (  ORDER BY CLOS_DT rows between 11 preceding and current row))*100 AS YTD_TOTAL_LOSS,
        
          -- Calculate MoM prev value
        LAG(Total_loss, 1) OVER (ORDER BY CLOS_DT) AS MoM_Prev_Net_total_loss,
        -- Calculate YoY prev value
        LAG(Total_loss , 12) OVER ( ORDER BY CLOS_DT) AS YoY_Prev_Net_total_loss
       
    FROM MONTHLY_AGG_TL
    
)
--select * from CALCULATED_METRICS

,FINAL_METRICS_TL AS (
    SELECT
        CLOS_DT,
        Total_loss,
        YTD_TOTAL_LOSS,
        -- Calculate MoM Change
        (Total_loss - MoM_Prev_Net_total_loss)*100 AS MoM_Net_total_loss_Change,
        -- Calculate YoY Change
        (Total_loss - YoY_Prev_Net_total_loss)*100 AS YoY_Net_total_loss_Change
    FROM CALCULATED_METRICS_TL
)
--select * from FINAL_METRICs
-- Final Step: Select the results for the latest month only
,final_Totloss_Calc as (
SELECT
    CLOS_DT,
    ROUND((Total_loss) * 100,1) AS Total_loss,
    ROUND(MoM_Net_total_loss_Change, 1) AS MoMChange,
    ROUND(YoY_Net_total_loss_Change, 1) AS YoYChange,
    ROUND(YTD_TOTAL_LOSS, 1) AS YTDNetTotLoss_pct
FROM FINAL_METRICS_TL
-- Use QUALIFY to get the latest month's data for each group
QUALIFY ROW_NUMBER() OVER ( ORDER BY CLOS_DT DESC) =1
)
--select * from final_Totloss_Calc
------------------------------------------------STARS Non-Injury Metric ---------------------------------------------
,BASE_STAR AS (
SELECT  ACTY.PNC_LOSS_SK
    ,IFF(LOSS_ACTY_NM = 'Initial Schedule Inspection - Auto', 1, 0) AS INIT_SCHED_INSP_QTY
    ,IFF(LOSS_ACTY_NM = 'Initial Obtain Estimate - Auto', 1, 0) AS INIT_OBT_EST_QTY
    ,ACTY.LOSS_ACTY_NM
    ,ACTY.LOSS_ACTIVITY_SK
    ,ACTY.NI_MBR_NR
    ,LOSS.LOSS_RPT_SEQ_NR
    ,LD.LOSS_DAMAGED_SUBJECT_SEQ_NR
    ,ACTY.NI_PRT_TRL_DGT_NR
    ,ACTY.FACT_EFFECTIVE_TS AS ACTIVITY_DATE
    ,ACTY.ACTY_ACTN_AGNT_UNIT_TYPE_NM
    ,ACTY.ACTY_ACTN_AGNT_UNIT_SUB_TYPE_NM
    ,ACTY.ACTY_ACTN_AGNT_UNIT_MST_NM
    ,ACTY.ACTY_ACTN_AGNT_UNIT_NR
    ,ACTY.ACTY_ACTN_AGNT_FILE_HND_NR
    ,ACTY.ACTY_ACTN_AGNT_EMP_NR
    ,REQ.SVC_RQST_ACTN_AGENT_EMPL_ID AS SALVAGE_EMP_ID 
    ,SVC.SVC_RQST_ACTN_AGENT_EMPL_ID AS MOI_EMP_ID  
    --- NEW INITIAL SCHED INSPECTION COMBO IND LOGIC
    ,REQ.REC_EFF_TS AS SALVAGE_TIMESTAMP
    ,SVC.REC_EFF_TS AS APPR_TIMESTAMP 
    ,CASE WHEN
        SALVAGE_TIMESTAMP IS NOT NULL AND APPR_TIMESTAMP IS NOT NULL 
        AND DATE_TRUNC('DAY', SALVAGE_TIMESTAMP) <= DATE_TRUNC('DAY', APPR_TIMESTAMP) 
        AND TIMESTAMPDIFF('HOUR', SALVAGE_TIMESTAMP, APPR_TIMESTAMP) >= 0   -- Salvage must be at or before appraisal
        AND TIMESTAMPDIFF('HOUR', SALVAGE_TIMESTAMP, APPR_TIMESTAMP) <= 1  -- And no more than 1 hour before/at the same time
    THEN 'Y' ELSE 'N'
    END AS COMBO_IND
    ------------------
    ,CASE WHEN WR_FIS.WORKER_PARTY_ID IS NULL AND COMBO_IND = 'Y' THEN REQ.SVC_RQST_ACTN_AGENT_EMPL_ID  
        ELSE ACTY.ACTY_ACTN_AGNT_EMP_NR END AS ACTY_ACTN_AGNT_EMP  
    ,IFF(ACTY_ACTN_AGNT_EMP ILIKE ANY ('GLAS4','GLAS5','PRESP','Z9001','Z9002','Z9005','Z9007','Z9009','Z9011','Z9017','Z9019','Z9031',
        'Z9032','Z9044','Z9045','Z9050','Z9062','Z9064','-','999SU','00001', 'SYSTEM', 'SYSUS'), 'Y', 'N') AS ACTY_DGTL_IND
    ,LOSS.LOSS_CAU_DC
    ,LOSS.LOSS_CAU_SUBTYP_DC
    ,LOSS.LOSS_DOM_FGN_LOC_DC
    ,LOSS.LOSS_LOC_DC
    ,LOSS.CNTC_METH_DC
    ,LOSS.CAT_IND
    ,LOSS.LOSS_DT AS DATE_OF_LOSS
    ,LOSS.SOURCE_SYSTEM
    ,LD.LOSS_DAMAGED_SUBJECT_SK
    ,LD.LOSS_DAMAGED_SUBJECT_VER_SK
    ,LD.VEH_DRV_IND
    ,LD.AUTO_CONF_TOT_LOSS_IND    
    ,LD.PROB_TOT_LOSS_IND
    ,LD.OWN_TYPE_DC
    ,LD.LOSS_ITEM_TYPE_DC
    ,LD.INIT_SCHD_INSP_DGTL_IND
    ,LD.INIT_SCHD_INSP_LOS_PROV_SK
    /*,CASE 
        WHEN ACTY.ACTY_MOI_CTG_DC = 'FIELD PROVIDER' AND COMBO_IND = 'Y' THEN 'TOTAL LOSS EVALUATION'
        WHEN ACTY.ACTY_MOI_CTG_DC = 'FIELD PROVIDER' AND COMBO_IND = 'N' THEN 'APPRAISER'
        WHEN ACTY.ACTY_MOI_CTG_DC = 'FIELD INSPECTION STATION' THEN 'TOTAL LOSS EVALUATION'
    ELSE ACTY.ACTY_MOI_CTG_DC
    END AS METHOD_OF_INSP*/
    ,CASE 
        WHEN LD.INIT_SCHD_INSP_MOI_CTG_DC = 'FIELD PROVIDER' AND COMBO_IND = 'Y' THEN 'TOTAL LOSS EVALUATION'
        WHEN LD.INIT_SCHD_INSP_MOI_CTG_DC = 'FIELD PROVIDER' AND COMBO_IND = 'N' THEN 'APPRAISER'
        WHEN LD.INIT_SCHD_INSP_MOI_CTG_DC = 'FIELD INSPECTION STATION' THEN 'TOTAL LOSS EVALUATION'
    ELSE LD.INIT_SCHD_INSP_MOI_CTG_DC 
    END AS INIT_SCH_MOI
    ,LD.INIT_SCHD_INSP_TS
    ,LD.LTE_SCHD_INSP_TS
    ,LD.LTE_SCHD_INSP_DGTL_IND
    --- NEW LOGIC EST RECEIVED MOI LOGIC
    ,RQ_COMB_ASGN_IND
    ,CASE 
        WHEN LD.INIT_EST_RECV_MOI_CTG_DC = 'FIELD PROVIDER' AND S.SVC_RQST_STAT_NM IN ('DRAFT', 'REQUESTED', 'VENDOR WAITING', 'IN PROGRESS') THEN 'TOTAL LOSS EVALUATION'
        WHEN LD.INIT_EST_RECV_MOI_CTG_DC = 'FIELD PROVIDER' AND S.SVC_RQST_STAT_NM IN ('WORK COMPLETE', 'DECLINED', 'CANCELED') THEN 'APPRAISER'
        WHEN LD.INIT_EST_RECV_MOI_CTG_DC = 'FIELD PROVIDER' THEN 'APPRAISER'
        WHEN LD.INIT_EST_RECV_MOI_CTG_DC = 'FIELD INSPECTION STATION' THEN 'TOTAL LOSS EVALUATION'
    ELSE LD.INIT_EST_RECV_MOI_CTG_DC 
    END AS INIT_EST_MOI
    ,S.REC_EFF_TS AS LATEST_SALVAGE_REQ_TS
    ,S.SVC_RQST_STAT_NM AS SALV_VER_STATUS
    ,CASE WHEN S.SVC_RQST_STAT_NM IN ('DRAFT', 'REQUESTED', 'VENDOR WAITING', 'IN PROGRESS') THEN ' Y' ELSE 'N' END AS PEND_VER_SALVAGE
    -----------------
    ,IFF(YEAR(INIT_SCHD_INSP_TS) = 1800, NULL, LD.INIT_SCHD_INSP_DT) AS INIT_SCHD_INSP_DT
    ,IFF(YEAR(LTE_SCHD_INSP_TS) = 1800, NULL, LD.LTE_SCHD_INSP_DT ) AS LTE_SCHD_INSP_DT
    ,LD.INIT_EST_RECV_TS
    ,LD.LTE_EST_RECV_TS
    ,IFF(YEAR(LD.INIT_EST_RECV_TS) = 1800, NULL, LD.INIT_EST_RECV_DT) AS INIT_EST_REC_DT
    ,IFF(YEAR(LD.LTE_EST_RECV_TS) = 1800, NULL, LD.LTE_EST_RECV_DT ) AS LTE_EST_REC_DT
    ,PRV.LOSS_PROVIDER_SK
    ,PRV.SVC_PROV_NM
    ,PRV.PSP_ID_NR
    ,CASE 
        WHEN PRV.SVC_PROV_NM LIKE '%VIRTUAL%' THEN 'VIRTUAL'
        WHEN PRV.SVC_PROV_NM LIKE '%VSPEC%' THEN 'VSPEC'
        WHEN PRV.SVC_PROV_NM LIKE '%PDR%' THEN 'PDR'
        WHEN PRV.SVC_PROV_NM = '%PREMIER%' THEN 'PREMIER'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTO ESTIMATING BY ASI%' THEN 'PHOTO ESTIMATING BY ASI'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTO ESTIMATING BY SNAPSHEET%' THEN 'PHOTO ESTIMATING BY SNAPSHEET'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTOESTIMATING BY SNAPSHEET%' THEN 'PHOTO ESTIMATING BY SNAPSHEET'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTOEST/SNAPSHEET%' THEN 'PHOTOEST/SNAPSHEET'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTOEST PLUS%' THEN 'PHOTOEST PLUS'
        WHEN PRV.SVC_PROV_NM LIKE '%SNAPSHEET%' THEN 'PHOTOEST PLUS'
        ELSE PRV.SVC_PROV_NM END AS ASSIGNMENT_FILTER
    ,CASE 
        WHEN PRV.SVC_PROV_NM LIKE '%VIRTUAL%' THEN 'VIRTUAL'
        WHEN PRV.SVC_PROV_NM LIKE '%VSPEC%' THEN 'VSPEC'
        WHEN PRV.SVC_PROV_NM LIKE '%PDR%' THEN 'PDR'
        WHEN PRV.SVC_PROV_NM = '%PREMIER%' THEN 'PREMIER'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTO ESTIMATING BY ASI%' THEN 'PHOTO ESTIMATING BY ASI'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTO ESTIMATING BY SNAPSHEET%' THEN 'PHOTO ESTIMATING BY SNAPSHEET'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTOESTIMATING BY SNAPSHEET%' THEN 'PHOTO ESTIMATING BY SNAPSHEET'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTOEST/SNAPSHEET%' THEN 'PHOTOEST/SNAPSHEET'
        WHEN PRV.SVC_PROV_NM LIKE '%PHOTOEST PLUS%' THEN 'PHOTOEST PLUS'
        WHEN PRV.SVC_PROV_NM LIKE '%SNAPSHEET%' THEN 'PHOTOEST PLUS'
        ELSE PRV.SVC_PROV_NM END AS ESTIMATE_FILTER
     --- Primary Claim Handler (PCH) currently - not at the time of activity
    ,WR.WORKER_PARTY_ID AS PCH_WORKER_PARTY_ID
    ,WR.JOB_TITLE_DC AS PCH_JOB_CLASS_DESC
    ,WR.INDIV_FULL_NM AS PCH_INDIV_NM 
    ,COALESCE(WR.MANAGER_LEVEL_NM, WR.DIRECTOR_LEVEL_NM, WR.EXEC_DIRECTOR_LEVEL_NM, WR.AVP_LEVEL_NM, WR.VP_LEVEL_NM, WR.SVP_LEVEL_NM) AS PCH_MANAGER_NM
    ,COALESCE(WR.DIRECTOR_LEVEL_NM, WR.EXEC_DIRECTOR_LEVEL_NM, WR.AVP_LEVEL_NM, WR.VP_LEVEL_NM, WR.SVP_LEVEL_NM) AS PCH_DIRECTOR_NM
    ,COALESCE(WR.EXEC_DIRECTOR_LEVEL_NM, WR.AVP_LEVEL_NM, WR.VP_LEVEL_NM, WR.SVP_LEVEL_NM) AS PCH_ED_NM
    ,COALESCE(WR.AVP_LEVEL_NM, WR.VP_LEVEL_NM, WR.SVP_LEVEL_NM) AS PCH_AVP_NM 
    ,COALESCE(WR.VP_LEVEL_NM, WR.SVP_LEVEL_NM) AS PCH_VP_NM
    ,WR.COST_CENTER_L11_TXT AS PCH_RESOURCE_LEVEL_11_TXT
    ,WR.COST_CENTER_L12_TXT AS PCH_RESOURCE_LEVEL_12_TXT
    ,WR.COST_CENTER_NM AS PCH_ORGANIZATION_UNIT_DC
    ,WR.CURRENT_RECORD_IND AS PCH_CURRENT_RECORD_IND
    ,CASE 
        WHEN PCH_RESOURCE_LEVEL_11_TXT ILIKE ('Auto Injury') AND PCH_RESOURCE_LEVEL_12_TXT ILIKE ANY ('%3P%', '%3RD%') THEN '3rd Party Injury'
        ELSE 'Other' 
    END AS Injury_FH_Filter
FROM PPNCCWH.CWH_CLAIMS.FC_LOSS_ACTIVITY ACTY
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS ON (ACTY.PNC_LOSS_SK = LOSS.PNC_LOSS_SK AND LOSS.CUR_VER_IND = 'Y')
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_DAMAGED_SUBJECT LD ON (ACTY.LOSS_DAMAGED_SUBJECT_SK = LD.LOSS_DAMAGED_SUBJECT_SK AND LD.CUR_VER_IND = 'Y')
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_SVC_RQST SVC ON SVC.LOSS_DAMAGED_SUBJECT_SK = LD.LOSS_DAMAGED_SUBJECT_SK AND SVC.INIT_VER_IND = 'Y' AND SVC.SVC_RQST_CTGY_NM = 'APPRAISAL' AND SVC.ORIGL_SVC_RQST_SCHED_QTY = 1
--------NEW LOGIC FOR EST RECEIVED MOI TYPE
LEFT JOIN ( SELECT REQ1.REC_EFF_TS, REQ1.LOSS_DAMAGED_SUBJECT_SK, REQ1.SVC_RQST_ACTN_AGENT_EMPL_ID 
            FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_SVC_RQST SVC1  
            INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_SVC_RQST REQ1 ON REQ1.LOSS_DAMAGED_SUBJECT_SK = SVC1.LOSS_DAMAGED_SUBJECT_SK AND REQ1.SVC_RQST_CTGY_NM = 'SALVAGE' AND REQ1.SVC_RQST_SCHED_QTY = 1 AND DATE_TRUNC('DAY', REQ1.REC_EFF_TS) <= DATE_TRUNC('DAY', SVC1.REC_EFF_TS)
            WHERE 1=1
                AND SVC1.INIT_VER_IND = 'Y' 
                AND SVC1.SVC_RQST_CTGY_NM = 'APPRAISAL' 
                AND SVC1.ORIGL_SVC_RQST_SCHED_QTY = 1
            QUALIFY ROW_NUMBER() OVER(PARTITION BY REQ1.LOSS_DAMAGED_SUBJECT_SK ORDER BY REQ1.REC_EFF_TS DESC) = 1
            ) REQ ON REQ.LOSS_DAMAGED_SUBJECT_SK = LD.LOSS_DAMAGED_SUBJECT_SK
LEFT JOIN  (SELECT R.REC_EFF_TS, R.LOSS_DAMAGED_SUBJECT_SK, RQ.SVC_RQST_STAT_NM, LD.INIT_EST_RECV_TS, RQ.COMB_ASGN_IND as RQ_COMB_ASGN_IND
            FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_SVC_RQST R
            INNER JOIN  PPNCCWH.CWH_CLAIMS.CV_LOSS_DAMAGED_SUBJECT LD ON R.LOSS_DAMAGED_SUBJECT_SK = LD.LOSS_DAMAGED_SUBJECT_SK AND LD.DEL_REC_IND = 'N' AND YEAR(LD.INIT_EST_RECV_TS) <> 1800
            INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_SVC_RQST RQ ON R.LOSS_SVC_RQST_SK = RQ.LOSS_SVC_RQST_SK AND RQ.REC_EFF_TS <= LD.INIT_EST_RECV_TS AND RQ.COMB_ASGN_IND = 'Y'
            WHERE 1=1
                AND R.SVC_RQST_CTGY_NM = 'SALVAGE'
                AND R.SVC_RQST_SCHED_QTY = 1 
            QUALIFY ROW_NUMBER() OVER(PARTITION BY RQ.LOSS_DAMAGED_SUBJECT_SK ORDER BY RQ.REC_EFF_TS DESC) = 1
            ) S ON S.LOSS_DAMAGED_SUBJECT_SK = LD.LOSS_DAMAGED_SUBJECT_SK AND LD.INIT_EST_RECV_TS > LATEST_SALVAGE_REQ_TS
-----------------------------------
LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PROVIDER PRV ON (ACTY.LOSS_PROVIDER_VER_SK = PRV.LOSS_PROVIDER_VER_SK)
LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR ON (WR.WORKER_PARTY_ID = LOSS.PRI_CLM_HND_EMP_NR AND WR.CURRENT_RECORD_IND = 'Y' AND WR.ACTIVE_IND = 'Y')
LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR_FIS ON ACTY.ACTY_ACTN_AGNT_EMP_NR = WR_FIS.WORKER_PARTY_ID 
        AND DATE(ACTY.FACT_EFFECTIVE_TS) >= DATE(WR_FIS.VALID_FROM_TS) 
        AND DATE(ACTY.FACT_EFFECTIVE_TS) < DATE(WR_FIS.VALID_TO_TS)                                             
WHERE LOSS_ACTY_NM IN ('Initial Schedule Inspection - Auto','Initial Obtain Estimate - Auto')
    AND ACTY.FACT_EFFECTIVE_DT >= (CURRENT_DATE () - INTERVAL '3 YEAR')
    AND PNC_LINE_OF_BUS_DC IN ('AUT','PERSONAL AUTO')
    ---and ld.loss_damaged_subject_sk = 225811254 --- no fix for this one
)
,MOI AS (
SELECT BASE.*
     ,AA.WORKER_PARTY_ID AS AA_WORKER_PARTY_ID
     ,AA.JOB_TITLE_DC AS AA_JOB_CLASS_DESC
     ,COALESCE(AA.MANAGER_LEVEL_NM, AA.DIRECTOR_LEVEL_NM, AA.EXEC_DIRECTOR_LEVEL_NM, AA.AVP_LEVEL_NM, AA.VP_LEVEL_NM, AA.SVP_LEVEL_NM) AS A_MANAGER_NM
     ,COALESCE(AA.DIRECTOR_LEVEL_NM, AA.EXEC_DIRECTOR_LEVEL_NM, AA.AVP_LEVEL_NM, AA.VP_LEVEL_NM, AA.SVP_LEVEL_NM) AS A_DIRECTOR_NM
     ,COALESCE(AA.EXEC_DIRECTOR_LEVEL_NM, AA.AVP_LEVEL_NM, AA.VP_LEVEL_NM, AA.SVP_LEVEL_NM) AS A_ED_NM
     ,COALESCE(AA.AVP_LEVEL_NM, AA.VP_LEVEL_NM, AA.SVP_LEVEL_NM) AS A_AVP_NM 
     ,COALESCE(AA.VP_LEVEL_NM, AA.SVP_LEVEL_NM) AS A_VP_NM
     ,CASE WHEN BASE.ACTY_ACTN_AGNT_EMP IN ('GLAS4','GLAS5','PRESP','Z9001','Z9002','Z9005','Z9007','Z9009','Z9011','Z9017','Z9019','Z9031',
         'Z9032','Z9044','Z9045','Z9050','Z9062','Z9064','-','999SU','00001', 'SYSTEM', 'SYSUS') THEN 'SYSTEM' ELSE AA.INDIV_FULL_NM END AS AA_INDIV_NM 
     ,CASE WHEN BASE.ACTY_ACTN_AGNT_EMP IN ('GLAS4','GLAS5','PRESP','Z9001','Z9002','Z9005','Z9007','Z9009','Z9011','Z9017','Z9019','Z9031',
         'Z9032','Z9044','Z9045','Z9050','Z9062','Z9064','-','999SU','00001', 'SYSTEM', 'SYSUS') THEN 'SYSTEM' ELSE A_MANAGER_NM END AS AA_MANAGER_NM
     ,CASE WHEN BASE.ACTY_ACTN_AGNT_EMP IN ('GLAS4','GLAS5','PRESP','Z9001','Z9002','Z9005','Z9007','Z9009','Z9011','Z9017','Z9019','Z9031',
         'Z9032','Z9044','Z9045','Z9050','Z9062','Z9064','-','999SU','00001', 'SYSTEM', 'SYSUS') THEN 'SYSTEM' ELSE A_DIRECTOR_NM END AS AA_DIRECTOR_NM
     ,CASE WHEN BASE.ACTY_ACTN_AGNT_EMP IN ('GLAS4','GLAS5','PRESP','Z9001','Z9002','Z9005','Z9007','Z9009','Z9011','Z9017','Z9019','Z9031',
         'Z9032','Z9044','Z9045','Z9050','Z9062','Z9064','-','999SU','00001', 'SYSTEM', 'SYSUS') THEN 'SYSTEM' ELSE A_ED_NM END AS AA_ED_NM
     ,CASE WHEN BASE.ACTY_ACTN_AGNT_EMP IN ('GLAS4','GLAS5','PRESP','Z9001','Z9002','Z9005','Z9007','Z9009','Z9011','Z9017','Z9019','Z9031',
         'Z9032','Z9044','Z9045','Z9050','Z9062','Z9064','-','999SU','00001', 'SYSTEM', 'SYSUS') THEN 'SYSTEM' ELSE A_AVP_NM END AS AA_AVP_NM
    ,AA.COST_CENTER_L11_TXT AS AA_RESOURCE_LEVEL_11_TXT
    ,AA.COST_CENTER_L12_TXT AS AA_RESOURCE_LEVEL_12_TXT
    ,AA.COST_CENTER_NM AS AA_ORGANIZATION_UNIT_DC
    ,AA.CURRENT_RECORD_IND AS AA_CURRENT_RECORD_IND
    ,CASE
        WHEN AA.WORKER_TYPE_CD = 'C' AND UPPER(AA.COST_CENTER_NM) ILIKE ('%TCS%') THEN 'TCS'
        WHEN AA.WORKER_TYPE_CD = 'C' AND UPPER(AA.COST_CENTER_NM) ILIKE ('%ALLCAT%') THEN 'Allcat'
        WHEN AA.WORKER_TYPE_CD = 'C' AND UPPER(AA.COST_CENTER_NM) ILIKE ('%INDEPENDENT%') THEN 'Allcat'
        WHEN AA.WORKER_TYPE_CD = 'C' AND UPPER(AA.COST_CENTER_NM) ILIKE ANY ('%SITEL%', '%FOUNDEVER%') THEN 'Sitel'
        WHEN AA.WORKER_TYPE_CD = 'C' AND UPPER(AA.COST_CENTER_NM) ILIKE ANY ('%TELETECH%', '%TTEC%') THEN 'Teletech'
        WHEN AA.WORKER_TYPE_CD = 'C' AND UPPER(AA.COST_CENTER_NM) ILIKE ('%ALACRITY%')OR BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ('%ALACRITY%') THEN 'Alacrity'
        WHEN AA.WORKER_TYPE_CD = 'C' THEN 'Other Vendor'
        ELSE 'Internal'
        END AS Internal_Vendor_Scheduled_Inspection
    ,LAG(Internal_Vendor_Scheduled_Inspection) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Internal_Vendor_Obtained_Estimate
    ,CASE 
        WHEN LOSS_ACTY_NM = 'Initial Schedule Inspection - Auto' THEN Internal_Vendor_Scheduled_Inspection
        WHEN LOSS_ACTY_NM = 'Initial Obtain Estimate - Auto' THEN Internal_Vendor_Obtained_Estimate
    ELSE NULL
    END AS Adjusted_Internal_Vendor               
    ,CASE
        WHEN NOT (BASE.ACTY_ACTN_AGNT_EMP ILIKE ANY ('-', 'Z9%', 'GLA%')) AND BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ANY ('Glass%', 'ROADSD') THEN 'Glass and Roadside'
        WHEN NOT (BASE.ACTY_ACTN_AGNT_EMP ILIKE ANY ('-', 'Z9%', 'GLA%'))  AND AA.COST_CENTER_NM ILIKE ANY ('Glass%', 'ROAD%') THEN 'Glass and Roadside'
        WHEN BASE.ACTY_ACTN_AGNT_EMP != '-' AND BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ('GLSSRD') THEN 'Glass and Roadside'
        WHEN BASE.ACTY_ACTN_AGNT_EMP ILIKE ('GLA%') THEN 'Glass and Roadside - Touchless' 
        WHEN BASE.ACTY_ACTN_AGNT_EMP ILIKE ANY ('-', 'Z9%') AND (BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ANY ('GLSSRD', 'ROAD%', '%GLA%') OR
             BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ANY ('GLSSRD', 'ROAD%', '%GLA%')) THEN 'Glass and Roadside - Touchless'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ('%Litigation%') THEN 'Litigation'
        WHEN BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ANY ('Lit%', 'ENTLIT') THEN 'Litigation'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ('Subrogation') THEN 'Subrogation'
        WHEN BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ('SUBRO') THEN 'Subrogation'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ('Auto Claims Catastrophe') THEN 'Auto CAT'
        WHEN BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ANY ('ACT CAT%', 'Non Injury CAT%') THEN 'Auto CAT'
        WHEN BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ('Auto CAT Vendor%') THEN 'Auto CAT Vendor'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ('Physical Damage') OR BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ('PHYDMG') THEN 'Physical Damage'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ('ATF%') THEN 'ATF'
        WHEN BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ('ATF%') THEN 'ATF'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ANY ('%FRK%', '%INTERNATIONAL%') THEN 'International'
        WHEN BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ('INT%') THEN 'International'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ('Auto Injury') AND AA.COST_CENTER_L12_TXT ILIKE ANY ('%3P%', '%3RD%') THEN 'Injury - 3rd Party'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ('Auto Injury') AND AA.COST_CENTER_L12_TXT ILIKE ANY ('%1P%', '%1ST%') THEN 'Injury - 1st Party' 
        WHEN BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ANY ('1INJ%', 'Auto Injury%') THEN 'Injury - 1st Party'
        WHEN BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ('3INJ%') THEN 'Injury - 3rd Party'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ANY ('%Contact Center%') THEN 'Contact Center'
        WHEN AA.JOB_TITLE_DC ILIKE ('Member Contact - Non Call Center (Contractor)') THEN 'Vendor'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ANY ('Auto Non Injury', 'Claims Auto Express') AND AA.JOB_TITLE_DC ILIKE ('Associate Auto Adjuster%') THEN 'Express Auto'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ANY ('Auto Non Injury', 'Claims Auto Core') AND AA.JOB_TITLE_DC ILIKE ('Auto Adjuster') THEN 'Core Auto'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ANY ('Auto Non Injury', 'Claims Auto Complex') AND AA.JOB_TITLE_DC ILIKE ('Sr. Auto Adjuster') THEN 'Complex Auto'
        WHEN AA.COST_CENTER_NM ILIKE ('% OVERNIGHT %') THEN 'Express Auto'
        WHEN AA.COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') THEN 'Auto Non Injury'
        WHEN BASE.ACTY_ACTN_AGNT_UNIT_MST_NM ILIKE ('DIGITAL LOSS') THEN 'Digital'
        WHEN Internal_Vendor_Scheduled_Inspection <> 'Internal' THEN 'Vendor'
        WHEN BASE.ACTY_ACTN_AGNT_EMP ILIKE ANY ('PRESP','Z9%','-','999SU','00001', 'SYSTEM', 'SYSUS') THEN 'System' --- added 'SYSUS'
        ELSE 'Other'
        END AS Operation_Scheduled_Inspection
    ,LAG(Operation_Scheduled_Inspection) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Operation_Obtained_Estimate
    ,CASE 
        WHEN LOSS_ACTY_NM = 'Initial Schedule Inspection - Auto' THEN Operation_Scheduled_Inspection
        WHEN LOSS_ACTY_NM = 'Initial Obtain Estimate - Auto' THEN Operation_Obtained_Estimate
    ELSE NULL
    END AS Adjusted_Operation
    ,LAG(AA_WORKER_PARTY_ID) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Est_Received_Worker_ID
    ,LAG(AA_JOB_CLASS_DESC) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Est_Received_Job_Class
    ,LAG(AA_INDIV_NM) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Est_Received_Indiv
    ,LAG(AA_MANAGER_NM) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Est_Received_Manager
    ,LAG(AA_DIRECTOR_NM) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Est_Received_Director
    ,LAG(AA_ED_NM) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Est_Received_ED
    ,LAG(AA_AVP_NM) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Est_Received_AVP
    ,LAG(ACTY_DGTL_IND) OVER(PARTITION BY BASE.PNC_LOSS_SK, BASE.LOSS_DAMAGED_SUBJECT_SEQ_NR ORDER BY BASE.ACTIVITY_DATE ASC) AS Est_Received_Digital_Indicator    
FROM BASE_STAR BASE
LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT CURR ON (UPPER(BASE.ACTY_ACTN_AGNT_EMP) = CURR.WORKER_PARTY_ID AND CURR.CURRENT_RECORD_IND = 'Y' AND CURR.ACTIVE_IND = 'Y')
LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT AA ON (UPPER(BASE.ACTY_ACTN_AGNT_EMP) = AA.WORKER_PARTY_ID AND DATE(BASE.ACTIVITY_DATE) >= DATE(AA.VALID_FROM_TS) AND DATE(BASE.ACTIVITY_DATE) < DATE(AA.VALID_TO_TS))
)

--select * from MOI      --select * from agg_cte
----------------------------------------------------------------------------------------
----------------- FINAL DATASET
----------------------------------------------------------------------------------------
--select * from Combined_ALR_CC;
,MONTHLY_AGG_STARS as (
    select 
        (last_day(date_trunc('month',ACTIVITY_DATE))) as ACTIVITY_DATE,
        sum(case when INIT_EST_MOI in ('DRP') and CAT_IND='N' and PROB_TOT_LOSS_IND='N' and LOSS_CAU_DC not in ('FLOOD','HAIL')
        and LOSS_LOC_DC  in ('ALABAMA','ALASKA','ARIZONA','ARKANSAS','CALIFORNIA','COLORADO','CONNECTICUT','DELAWARE','DISTRICT OF COLUMBIA','FLORIDA','GEORGIA','HAWAII','IDAHO','ILLINOIS','INDIANA','IOWA','KANSAS','KENTUCKY','LOUISIANA','MAINE','MARYLAND','MICHIGAN','MINNESOTA','MISSISSIPPI','MISSOURI','MONTANA','NEBRASKA','NEVADA','NEW HAMPSHIRE','NEW JERSEY','NEW MEXICO','NEW YORK','NORTH CAROLINA','NORTH DAKOTA','OHIO','OKLAHOMA','OREGON','PENNSYLVANIA','SOUTH CAROLINA','SOUTH DAKOTA','TENNESSEE','TEXAS','UTAH','VERMONT','VIRGINIA','WASHINGTON','WEST VIRGINIA','WISCONSIN','WYOMING') 
        and ADJUSTED_OPERATION IN ('ATF','Auto CAT','Auto Non Injury','Express Auto','Core Auto','Complex Auto','Contact Center','Glass and Roadside','Injury - 1st Party','Injury - 3rd Party','International','Litigation','Other','Physical Damage','Subrogation','System','Vendor') and SOURCE_SYSTEM ='CC'  then INIT_OBT_EST_QTY else 0 end)
        +
sum(case when INIT_EST_MOI in ('DRIVE IN') and CAT_IND='N' and PROB_TOT_LOSS_IND='N' and LOSS_CAU_DC not in ('FLOOD','HAIL')
        and LOSS_LOC_DC  in ('ALABAMA','ALASKA','ARIZONA','ARKANSAS','CALIFORNIA','COLORADO','CONNECTICUT','DELAWARE','DISTRICT OF COLUMBIA','FLORIDA','GEORGIA','HAWAII','IDAHO','ILLINOIS','INDIANA','IOWA','KANSAS','KENTUCKY','LOUISIANA','MAINE','MARYLAND','MICHIGAN','MINNESOTA','MISSISSIPPI','MISSOURI','MONTANA','NEBRASKA','NEVADA','NEW HAMPSHIRE','NEW JERSEY','NEW MEXICO','NEW YORK','NORTH CAROLINA','NORTH DAKOTA','OHIO','OKLAHOMA','OREGON','PENNSYLVANIA','SOUTH CAROLINA','SOUTH DAKOTA','TENNESSEE','TEXAS','UTAH','VERMONT','VIRGINIA','WASHINGTON','WEST VIRGINIA','WISCONSIN','WYOMING') 
        and ADJUSTED_OPERATION IN ('ATF','Auto CAT','Auto Non Injury','Express Auto','Core Auto','Complex Auto','Contact Center','Glass and Roadside','Injury - 1st Party','Injury - 3rd Party','International','Litigation','Other','Physical Damage','Subrogation','System','Vendor') and SOURCE_SYSTEM ='CC'  then INIT_OBT_EST_QTY else 0 end) as numerator_Inital_Estimate_Quantity,

        sum(case when CAT_IND='N' and PROB_TOT_LOSS_IND='N' and LOSS_CAU_DC not in ('FLOOD','HAIL')
        and LOSS_LOC_DC  in ('ALABAMA','ALASKA','ARIZONA','ARKANSAS','CALIFORNIA','COLORADO','CONNECTICUT','DELAWARE','DISTRICT OF COLUMBIA','FLORIDA','GEORGIA','HAWAII','IDAHO','ILLINOIS','INDIANA','IOWA','KANSAS','KENTUCKY','LOUISIANA','MAINE','MARYLAND','MICHIGAN','MINNESOTA','MISSISSIPPI','MISSOURI','MONTANA','NEBRASKA','NEVADA','NEW HAMPSHIRE','NEW JERSEY','NEW MEXICO','NEW YORK','NORTH CAROLINA','NORTH DAKOTA','OHIO','OKLAHOMA','OREGON','PENNSYLVANIA','SOUTH CAROLINA','SOUTH DAKOTA','TENNESSEE','TEXAS','UTAH','VERMONT','VIRGINIA','WASHINGTON','WEST VIRGINIA','WISCONSIN','WYOMING') 
        and ADJUSTED_OPERATION IN ('ATF','Auto CAT','Auto Non Injury','Express Auto','Core Auto','Complex Auto','Contact Center','Glass and Roadside','Injury - 1st Party','Injury - 3rd Party','International','Litigation','Other','Physical Damage','Subrogation','System','Vendor') and SOURCE_SYSTEM ='CC'  then INIT_OBT_EST_QTY else 0 end) as denominator_Inital_Estimate_Quantity
        
        FROM MOI
    WHERE ACTIVITY_DATE IS NOT NULL 
     --and CAT_IND='N'
    --and PROB_TOT_LOSS_IND='N'
  -- and INIT_EST_MOI in ('DRIVE IN','DRP')
   -- and LOSS_LOC_DC not in ('MASSACHUSETTS','RHODE ISLAND')
   -- and LOSS_CAU_DC not in ('FLOOD','HAIL')
   --and INIT_EST_MOI in ('APPRAISER','DRIVE IN','DRP','PHOTO ESTIMATING','TOTAL LOSS EVALUATION')
   and INIT_SCH_MOI in ('APPRAISER','DRIVE IN','DRP','PHOTO ESTIMATING','TOTAL LOSS EVALUATION')
    --and INIT_OBT_EST_QTY = '1'
    GROUP BY
        1
)

--select * from MONTHLY_AGG_STARS

,CALCULATED_METRICS_STARS AS (
    SELECT
        ACTIVITY_DATE,
        (numerator_Inital_Estimate_Quantity/NULLIF(denominator_Inital_Estimate_Quantity,0))  as star_Metric,
        -- Calculate running YTD totals for Net Subro and Expected Recovery
        avg(star_Metric) OVER (PARTITION BY YEAR(ACTIVITY_DATE) ORDER BY ACTIVITY_DATE ) AS YTD_Net_Star,
          -- Calculate MoM prev value
        LAG((numerator_Inital_Estimate_Quantity/denominator_Inital_Estimate_Quantity), 1) OVER (ORDER BY ACTIVITY_DATE) AS MoM_Prev_Netsar,
        -- Calculate YoY prev value
        LAG(numerator_Inital_Estimate_Quantity/denominator_Inital_Estimate_Quantity , 12) OVER ( ORDER BY ACTIVITY_DATE) AS YoY_Prev_Netstar
        
       
    FROM MONTHLY_AGG_STARS
)
--select * from CALCULATED_METRICS_STARS

,FINAL_METRICS_STARS AS (
    SELECT
        ACTIVITY_DATE,
        star_Metric,
        YTD_Net_Star,
       
        -- Calculate MoM Change
        (star_Metric - MoM_Prev_Netsar)*100 AS MoM_NetStar_Change,
        -- Calculate YoY Change
        (star_Metric - YoY_Prev_Netstar)*100 AS YoY_NetStar_Change
    FROM CALCULATED_METRICS_STARS
)

-- Final Step: Select the results for the latest month only
--select * from FINAL_METRICS
,Final_STAR_Calc as (
SELECT
    TO_DATE(ACTIVITY_DATE) AS ACTIVITY_MONTH,
    ROUND(star_Metric*100,2) as STARS_PCT,
    ROUND(MoM_NetStar_Change, 1) AS MOM_CHANGE_PP,
    ROUND(YoY_NetStar_Change, 1) AS YOY_CHANGE_PP,
    ROUND(YTD_Net_Star * 100, 2) AS YTD_STARS_PCT
FROM FINAL_METRICS_STARS
QUALIFY ROW_NUMBER() OVER (ORDER BY ACTIVITY_MONTH DESC) =1
--ORDER BY ACTIVITY_MONTH DESC

)

----------------------------------------------- INJURY QUERY--------------------------------------------------------------------------
, Dates as (
select cast(current_date() as DATE) as RunDate

--Choose one of the two effective dates below
,max(fact_effective_dt) as AsOfDate
-- ,cast('2026-09-30' as Date) as AsOfDate
--End

,date_from_parts(year(AsOfDate),month(AsOfDate),'1') as MoBegin
,date_from_parts(year(AsOfDate),'1','1') as YrBegin
,last_day(dateadd('month',-1,AsOfDate),'month') as PriorMoAsOfDate
,date_from_parts(year(PriorMoAsOfDate),month(PriorMoAsOfDate),'1') as PriorMoBegin
,last_day(dateadd('year',-1,AsOfDate),'month') as PriorYrAsOfDate
,date_from_parts(year(PriorYrAsOfDate),month(PriorYrAsOfDate),'1') as PriorYrMoBegin
,date_from_parts(year(PriorYrAsOfDate),'1','1') as PriorYrBegin
from ppnccwh.cwh_claims.cv_loss_exposure
group by all
)

--exposures as of WeekEndDT
,expo_versions as ( -- ONE pass over exposure history (was 3 separate full window sorts for expo / monthpriorexpo / yearpriorexpo)
select e.*
,max(e.loss_xpo_ver_seq_nr) over (partition by e.loss_exposure_sk) as zz_max_seq_cur
,max(iff(e.loss_xpo_ver_seq_nr is null, 1, 0)) over (partition by e.loss_exposure_sk) as zz_null_seq_cur
,max(iff(e.fact_effective_dt <= (select PriorMoAsOfDate from Dates), e.loss_xpo_ver_seq_nr, null)) over (partition by e.loss_exposure_sk) as zz_max_seq_mo
,max(iff(e.fact_effective_dt <= (select PriorMoAsOfDate from Dates) and e.loss_xpo_ver_seq_nr is null, 1, 0)) over (partition by e.loss_exposure_sk) as zz_null_seq_mo
,max(iff(e.fact_effective_dt <= (select PriorYrAsOfDate from Dates), e.loss_xpo_ver_seq_nr, null)) over (partition by e.loss_exposure_sk) as zz_max_seq_yr
,max(iff(e.fact_effective_dt <= (select PriorYrAsOfDate from Dates) and e.loss_xpo_ver_seq_nr is null, 1, 0)) over (partition by e.loss_exposure_sk) as zz_null_seq_yr
from ppnccwh.cwh_claims.cv_loss_exposure e
where e.fact_effective_dt <= (select AsOfDate from Dates)  -- PriorMo/PriorYr cut-offs are always earlier than AsOfDate
)

--exposures as of WeekEndDT (same row as before: latest version; NULL seq first, exactly like ORDER BY ... DESC)
,expo as (
select * exclude (zz_max_seq_cur, zz_null_seq_cur, zz_max_seq_mo, zz_null_seq_mo, zz_max_seq_yr, zz_null_seq_yr)
from expo_versions
where (zz_null_seq_cur = 1 and loss_xpo_ver_seq_nr is null) or (zz_null_seq_cur = 0 and loss_xpo_ver_seq_nr = zz_max_seq_cur)
qualify row_number() over (partition by loss_exposure_sk order by loss_xpo_ver_seq_nr desc) = 1
)

,monthpriorexpo as (
select * exclude (zz_max_seq_cur, zz_null_seq_cur, zz_max_seq_mo, zz_null_seq_mo, zz_max_seq_yr, zz_null_seq_yr)
from expo_versions
where fact_effective_dt <= (select PriorMoAsOfDate from Dates)
  and ((zz_null_seq_mo = 1 and loss_xpo_ver_seq_nr is null) or (zz_null_seq_mo = 0 and loss_xpo_ver_seq_nr = zz_max_seq_mo))
qualify row_number() over (partition by loss_exposure_sk order by loss_xpo_ver_seq_nr desc) = 1
)

,yearpriorexpo as (
select * exclude (zz_max_seq_cur, zz_null_seq_cur, zz_max_seq_mo, zz_null_seq_mo, zz_max_seq_yr, zz_null_seq_yr)
from expo_versions
where fact_effective_dt <= (select PriorYrAsOfDate from Dates)
  and ((zz_null_seq_yr = 1 and loss_xpo_ver_seq_nr is null) or (zz_null_seq_yr = 0 and loss_xpo_ver_seq_nr = zz_max_seq_yr))
qualify row_number() over (partition by loss_exposure_sk order by loss_xpo_ver_seq_nr desc) = 1
)





--
,ORIG_OPEN as (
select 'ORIG OPEN COUNT' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
,expo.clm_grp_lev_3_dc
,expo.clm_grp_lev_5_dc
-- ,expo.xpo_origl_open_dt
,cast(count(DISTINCT LOSS_EXPOSURE_SK) as float(3)) as METRIC_VALUE
from expo
where (expo.clm_grp_lev_5_dc in ('BI','UMBI') or expo.clm_grp_lev_3_dc = 'UMBRELLA')
    and expo.xpo_origl_open_dt >= (select MoBegin from Dates)
    and expo.xpo_stat_dc <> 'VOID'
group by all
)



,ORIG_OPEN_YTD as (
select 'ORIG OPEN COUNT' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
,expo.clm_grp_lev_3_dc
,expo.clm_grp_lev_5_dc
-- ,expo.xpo_origl_open_dt
,cast(count(DISTINCT LOSS_EXPOSURE_SK) as float(3)) as METRIC_VALUE
from expo
where (expo.clm_grp_lev_5_dc in ('BI','UMBI') or expo.clm_grp_lev_3_dc = 'UMBRELLA')
    and expo.xpo_origl_open_dt >= (select YrBegin from Dates)
    and expo.xpo_stat_dc <> 'VOID'
group by all
)

,Injury_Open as (
select 'BI/UMBI Orig Open' as Metric
,x1.RunDate AS RunDate
,x1.AsofDate AS AsOfDate
,sum(x1.Metric_value) as Metric_Value
,x2.YTD as YTD
from Orig_Open x1
left join (select Metric, sum(Metric_Value) as YTD from Orig_Open_Ytd where clm_grp_lev_5_dc in ('BI','UMBI') group by 1) x2 on x1.metric = x2.metric
where clm_grp_lev_5_dc in ('BI','UMBI')
group by all
)

,UMB_Open as (
select 'Umbrella Orig Open' as Metric
,x1.RunDate as RunDate
,x1.AsofDate as ASOfDate
,sum(x1.Metric_value) as Metric_Value
,x2.YTD as YTD
from Orig_Open x1
left join (select Metric, sum(Metric_Value) as YTD from Orig_Open_Ytd where clm_grp_lev_3_dc = 'UMBRELLA' group by 1) x2 on x1.metric = x2.metric
where clm_grp_lev_3_dc = 'UMBRELLA'
group by all
)


,TPI_PEND as (
select 'PEND Count' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
,expo.clm_grp_lev_3_dc
,expo.clm_grp_lev_5_dc
-- ,expo.loss_exposure_sk
-- ,expo.xpo_stat_dc
-- ,expo.xpo_origl_open_dt
,cast(count(distinct expo.loss_exposure_sk) as float(3)) as METRIC_VALUE
from expo
where expo.xpo_pend_ind = 'Y'
    and (expo.clm_grp_lev_5_dc in ('BI','UMBI','PIP','MP') or expo.clm_grp_lev_3_dc = 'UMBRELLA')
group by all
)

,Injury_Pend as (
select 'BI/UMBI PEND' as Metric
,RunDate
,AsofDate
,sum(Metric_value) as Metric_Value
from TPI_PEND
where clm_grp_lev_5_dc in ('BI','UMBI')
group by all
)

,UMB_Pend as (
select 'Umbrella PEND' as Metric
,RunDate
,AsofDate
,sum(Metric_value) as Metric_Value
from TPI_PEND
where clm_grp_lev_3_dc = 'UMBRELLA'
group by all
)

,TPI_PEND_MO_PRIOR as (
select 'PEND Count' as Metric
,(select RunDate from Dates) as RunDate
,(select PriorMoAsOfDate from Dates) as AsOfDate
,clm_grp_lev_3_dc
,clm_grp_lev_5_dc
-- ,expo.loss_exposure_sk
-- ,expo.xpo_stat_dc
-- ,expo.xpo_origl_open_dt
,cast(count(distinct loss_exposure_sk) as float(3)) as METRIC_VALUE
from monthpriorexpo
where xpo_pend_ind = 'Y'
    and (clm_grp_lev_5_dc in ('BI','UMBI','PIP','MP') or clm_grp_lev_3_dc = 'UMBRELLA')
group by all
)

,Injury_Pend_MO_PRIOR as (
select 'BI/UMBI PEND' as Metric
,RunDate
,AsofDate
,sum(Metric_value) as Metric_Value
from TPI_PEND_MO_PRIOR
where clm_grp_lev_5_dc in ('BI','UMBI')
group by all
)


,UMB_Pend_MO_PRIOR as (
select 'Umbrella PEND' as Metric
,RunDate
,AsofDate
,sum(Metric_value) as Metric_Value
from TPI_PEND_MO_PRIOR
where clm_grp_lev_3_dc = 'UMBRELLA'
group by all
)


,TPI_PEND_YR_PRIOR as (
select 'PEND Count' as Metric
,(select RunDate from Dates) as RunDate
,(select PriorYrAsOfDate from Dates) as AsOfDate
,clm_grp_lev_3_dc
,clm_grp_lev_5_dc
-- ,expo.loss_exposure_sk
-- ,expo.xpo_stat_dc
-- ,expo.xpo_origl_open_dt
,cast(count(distinct loss_exposure_sk) as float(3)) as METRIC_VALUE
from yearpriorexpo
where xpo_pend_ind = 'Y'
    and (clm_grp_lev_5_dc in ('BI','UMBI','PIP','MP') or clm_grp_lev_3_dc = 'UMBRELLA')
group by all
)

,Injury_Pend_YR_PRIOR as (
select 'BI/UMBI PEND' as Metric
,RunDate
,AsofDate
,sum(Metric_value) as Metric_Value
from TPI_PEND_YR_PRIOR
where clm_grp_lev_5_dc in ('BI','UMBI')
group by all
)

,UMB_Pend_YR_PRIOR as (
select 'Umbrella PEND' as Metric
,RunDate
,AsofDate
,sum(Metric_value) as Metric_Value
from TPI_PEND_YR_PRIOR
where clm_grp_lev_3_dc = 'UMBRELLA'
group by all
)

,Injury_Pend_Total as (
select 'BI/UMBI PEND' as Metric
,x1.RunDate
,x1.AsOfDate AS AsOfDate
,x1.Metric_Value AS Metric_Value
,cast(x1.Metric_Value/x2.Metric_value - 1 as float(3))*100 as MoM
,cast(x1.Metric_Value/x3.Metric_value - 1 as float(3))*100 as YoY
from Injury_Pend x1
left join Injury_Pend_Mo_Prior x2 on x1.rundate = x2.rundate
left join Injury_Pend_Yr_Prior x3 on x1.rundate = x3.rundate
)

,UMB_Pend_Total as (
select 'Umbrella Pending' as Metric
,x1.RunDate
,x1.AsOfDate
,x1.Metric_Value
,ROUND(cast(x1.Metric_Value/x2.Metric_value - 1 as float(3)),3)*100 as MoM
,ROUND(cast(x1.Metric_Value/x3.Metric_value - 1 as float(3)),3)*100 as YoY
from UMB_Pend x1
left join UMB_Pend_Mo_Prior x2 on x1.rundate = x2.rundate
left join UMB_Pend_Yr_Prior x3 on x1.rundate = x3.rundate
)


,alloc as (
select allo.loss_exposure_sk
,allo.pnc_loss_sk
,sum(alloc_net_indm_amt) as NetIndPTD
from ppnccwh.cwh_claims.cv_loss_allocation allo
where allo.fact_effective_dt <= (select AsOfDate from Dates)
    and allo.fact_effective_dt >= (select MoBegin from Dates)
group by all
)

,alloc_YTD as (
select allo.loss_exposure_sk
,allo.pnc_loss_sk
,sum(alloc_net_indm_amt) as NetIndPTD
from ppnccwh.cwh_claims.cv_loss_allocation allo
where allo.fact_effective_dt <= (select AsOfDate from Dates)
    and allo.fact_effective_dt >= (select YrBegin from Dates)
group by all
)

,alloc_YTD_PRIOR as (
select allo.loss_exposure_sk
,allo.pnc_loss_sk
,sum(alloc_net_indm_amt) as NetIndPTD
from ppnccwh.cwh_claims.cv_loss_allocation allo
where allo.fact_effective_dt <= (select PriorYrAsOfDate from Dates)
    and allo.fact_effective_dt >= (select PriorYrBegin from Dates)
group by all
)

,PaidSev as (
select expo.clm_grp_lev_3_dc
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
-- ,expo.loss_exposure_sk
,sum(alloc.NetIndPTD) as NetIndemnityPTD
,sum(FCWP.XPO_FCWP_QTY) as FCWP_QTY
from expo
left join alloc on expo.loss_exposure_sk = alloc.loss_exposure_sk
left join (
    select loss_exposure_sk
                ,xpo_fcwp_qty
            from ppnccwh.cwh_claims.cv_loss_exposure
            where XPO_FCWP_QTY = 1
                and fact_effective_dt <= (select AsOfDate from Dates)
                and fact_effective_dt >= (select MoBegin from Dates)
            group by all
        ) FCWP on FCWP.loss_exposure_sk = expo.loss_exposure_sk
where expo.clm_grp_lev_5_dc in ('BI','UMBI')
group by all
-- having (NetIndemnityPTD <> 0 or FCWP_QTY is NOT NULL)
)

,PaidSev_YTD as (
select expo.clm_grp_lev_3_dc
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
-- ,expo.loss_exposure_sk
,sum(alloc_YTD.NetIndPTD) as NetIndemnityPTD
,sum(FCWP.XPO_FCWP_QTY) as FCWP_QTY
from expo
left join alloc_YTD on expo.loss_exposure_sk = alloc_YTD.loss_exposure_sk
left join (
    select loss_exposure_sk
                ,xpo_fcwp_qty
            from ppnccwh.cwh_claims.cv_loss_exposure
            where XPO_FCWP_QTY = 1
                and fact_effective_dt <= (select AsOfDate from Dates)
                and fact_effective_dt >= (select YrBegin from Dates)
            group by all
        ) FCWP on FCWP.loss_exposure_sk = expo.loss_exposure_sk
where expo.clm_grp_lev_5_dc in ('BI','UMBI')
group by all
-- having (NetIndemnityPTD <> 0 or FCWP_QTY is NOT NULL)
)

,PaidSev_YTD_PRIOR as (
select yearpriorexpo.clm_grp_lev_3_dc
,(select RunDate from Dates) as RunDate
,(select PriorYrAsOfDate from Dates) as AsOfDate
-- ,expo.loss_exposure_sk
,sum(alloc_YTD_PRIOR.NetIndPTD) as NetIndemnityPTD
,sum(FCWP.XPO_FCWP_QTY) as FCWP_QTY
from yearpriorexpo
left join alloc_YTD_PRIOR on yearpriorexpo.loss_exposure_sk = alloc_YTD_PRIOR.loss_exposure_sk
left join (
    select loss_exposure_sk
                ,xpo_fcwp_qty
            from ppnccwh.cwh_claims.cv_loss_exposure
            where XPO_FCWP_QTY = 1
                and fact_effective_dt <= (select PriorYrAsOfDate from Dates)
                and fact_effective_dt >= (select PriorYrBegin from Dates)
            group by all
        ) FCWP on FCWP.loss_exposure_sk = yearpriorexpo.loss_exposure_sk
where yearpriorexpo.clm_grp_lev_5_dc in ('BI','UMBI')
group by all
-- having (NetIndemnityPTD <> 0 or FCWP_QTY is NOT NULL)
)

,PaidSevAgg as (
select 'BI/UMBI Paid Severity' as Metric
,RunDate
,AsOfDate
-- ,clm_grp_lev_3_dc
-- ,'BI + UMBI' as Coverge
,cast(NetIndemnityPTD/FCWP_QTY as float(3)) as METRIC_VALUE
from PaidSev
-- group by all
)

,PaidSevAgg_YTD as (
select 'BI/UMBI Paid Severity' as Metric
,RunDate
,AsOfDate
-- ,clm_grp_lev_3_dc
-- ,'BI + UMBI' as Coverge
,cast(NetIndemnityPTD/FCWP_QTY as float(3)) as YTD
from PaidSev_YTD
-- group by all
)

,PaidSevAgg_YTD_PRIOR as (
select 'BI/UMBI Paid Severity' as Metric
,RunDate
,AsOfDate
-- ,clm_grp_lev_3_dc
-- ,'BI + UMBI' as Coverge
,cast(NetIndemnityPTD/FCWP_QTY as float(3)) as YTD
from PaidSev_YTD_PRIOR
-- group by all
)

,alloc_MO_PRIOR as (
select allo.loss_exposure_sk
,allo.pnc_loss_sk
,sum(alloc_net_indm_amt) as NetIndPTD
from ppnccwh.cwh_claims.cv_loss_allocation allo
where allo.fact_effective_dt <= (select PriorMoAsOfDate from Dates)
    and allo.fact_effective_dt >= (select PriorMoBegin from Dates)
group by all
)

,PaidSev_MO_PRIOR as (
select expo.clm_grp_lev_3_dc
,(select RunDate from Dates) as RunDate
,(select PriorMoAsOfDate from Dates) as AsOfDate
-- ,expo.loss_exposure_sk
,sum(alloc.NetIndPTD) as NetIndemnityPTD
,sum(FCWP.XPO_FCWP_QTY) as FCWP_QTY
from monthpriorexpo expo
left join alloc_mo_prior alloc on expo.loss_exposure_sk = alloc.loss_exposure_sk
left join (
    select loss_exposure_sk
                ,xpo_fcwp_qty
            from ppnccwh.cwh_claims.cv_loss_exposure
            where XPO_FCWP_QTY = 1
                and fact_effective_dt <= (select PriorMoAsOfDate from Dates)
                and fact_effective_dt >= (select PriorMoBegin from Dates)
            group by all
        ) FCWP on FCWP.loss_exposure_sk = expo.loss_exposure_sk
where expo.clm_grp_lev_5_dc in ('BI','UMBI')
group by all
-- having (NetIndemnityPTD <> 0 or FCWP_QTY is NOT NULL)
)

,PaidSevAgg_MO_PRIOR as (
select 'BI/UMBI Paid Severity' as Metric
,RunDate
,AsOfDate
-- ,clm_grp_lev_3_dc
-- ,'BI + UMBI' as Coverge
,cast(NetIndemnityPTD/FCWP_QTY as float(3)) as METRIC_VALUE
from PaidSev_MO_PRIOR
-- group by all
)


,alloc_YR_PRIOR as (
select allo.loss_exposure_sk
,allo.pnc_loss_sk
,sum(alloc_net_indm_amt) as NetIndPTD
from ppnccwh.cwh_claims.cv_loss_allocation allo
where allo.fact_effective_dt <= (select PriorYrAsOfDate from Dates)
    and allo.fact_effective_dt >= (select PriorYrMoBegin from Dates)
group by all
)

,PaidSev_YR_PRIOR as (
select expo.clm_grp_lev_3_dc
,(select RunDate from Dates) as RunDate
,(select PriorYrAsOfDate from Dates) as AsOfDate
-- ,expo.loss_exposure_sk
,sum(alloc.NetIndPTD) as NetIndemnityPTD
,sum(FCWP.XPO_FCWP_QTY) as FCWP_QTY
from yearpriorexpo expo
left join alloc_yr_prior alloc on expo.loss_exposure_sk = alloc.loss_exposure_sk
left join (
    select loss_exposure_sk
                ,xpo_fcwp_qty
            from ppnccwh.cwh_claims.cv_loss_exposure
            where XPO_FCWP_QTY = 1
                and fact_effective_dt <= (select PriorYrAsOfDate from Dates)
                and fact_effective_dt >= (select PriorYrMoBegin from Dates)
            group by all
        ) FCWP on FCWP.loss_exposure_sk = expo.loss_exposure_sk
where expo.clm_grp_lev_5_dc in ('BI','UMBI')
group by all
-- having (NetIndemnityPTD <> 0 or FCWP_QTY is NOT NULL)
)


,PaidSevAgg_Yr_PRIOR as (
select 'BI/UMBI Paid Severity' as Metric
,RunDate
,AsOfDate
-- ,clm_grp_lev_3_dc
-- ,'BI + UMBI' as Coverge
,cast(NetIndemnityPTD/FCWP_QTY as float(3)) as METRIC_VALUE
from PaidSev_Yr_PRIOR
-- group by all
)

,PaidSevAgg_TOTAL as (
select 'BI/UMBI Paid Severity' as Metric
,x1.RunDate AS RunDate
,x1.AsOfDate AS AsOfDate
,ROUND(x1.Metric_Value) AS METRIC_VALUE
,cast(x1.Metric_Value/x2.Metric_value - 1 as float(3))*100 as MoM
,cast(x1.Metric_Value/x3.Metric_value - 1 as float(3))*100 as YoY
,x4.YTD AS YTD
,cast(x4.YTD/x5.YTD - 1 as float(3)) as YoY_YTD
from PaidSevAgg x1
left join PaidSevAgg_Mo_Prior x2 on x1.rundate = x2.rundate
left join PaidSevAgg_Yr_Prior x3 on x1.rundate = x3.rundate
left join PaidSevAgg_YTD x4 on x1.rundate = x4.rundate
left join PaidSevAgg_YTD_PRIOR x5 on x1.rundate = x5.rundate
)


,LitData as (
    select expo.xpo_lwst_exst_ind
    ,expo.loss_exposure_sk
    ,expo.fact_effective_dt as LWST_ADD_DT
    ,last_day(LWST_ADD_DT, 'month') as LWST_ADD_MO
    ,year(LWST_ADD_DT) as LWST_ADD_YR
    ,clm_grp_lev_3_dc
    ,clm_grp_lev_5_dc
    from ppnccwh.cwh_claims.cv_loss_exposure expo
    where expo.clm_grp_lev_5_dc = 'BI'
        -- and loss.loss_dt >= '2019-01-01'
        and expo.xpo_lwst_exst_ind = 'Y'
        and expo.xpo_origl_open_dt <> '1800-01-01'
    qualify row_number() over (partition by expo.loss_exposure_sk order by expo.loss_xpo_ver_seq_nr asc) = 1
)

,LitCnts as (
select 'BI Lit Rate' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
-- ,clm_grp_lev_3_dc
-- ,clm_grp_lev_5_dc
,count(distinct loss_exposure_sk) as Lit_Added
,x2.MoOpens
from litdata x1
left join (select count(distinct loss_exposure_sk) as MoOpens from expo where xpo_origl_open_dt >= (select MoBegin from Dates) and clm_grp_lev_5_dc = 'BI') x2
where LWST_ADD_DT >= (select MoBegin from Dates)
    and LWST_ADD_DT <= (select AsOfDate from Dates)
group by all
)


,LitRate as (
select 'BI Lit Rate' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
,cast(Lit_Added/MoOpens as float(3)) as METRIC_VALUE
from LitCnts
)

,LitCntsMoPrior as (
select 'BI Lit Rate' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
-- ,clm_grp_lev_3_dc
-- ,clm_grp_lev_5_dc
,count(distinct loss_exposure_sk) as Lit_Added
,x2.MoOpens
from litdata x1
left join (select count(distinct loss_exposure_sk) as MoOpens from expo where xpo_origl_open_dt >= (select PriorMoBegin from Dates) and xpo_origl_open_dt < (select MoBegin from Dates) and clm_grp_lev_5_dc = 'BI') x2
where LWST_ADD_DT >= (select PriorMoBegin from Dates)
    and LWST_ADD_DT < (select MoBegin from Dates)
group by all
)

,LitRateMoPrior as (
select 'BI Lit Rate' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
,cast((Lit_Added/MoOpens) as float(3)) as METRIC_VALUE
from LitCntsMoPrior
)

,LitCntsYrPrior as (
select 'BI Lit Rate' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
-- ,clm_grp_lev_3_dc
-- ,clm_grp_lev_5_dc
,count(distinct loss_exposure_sk) as Lit_Added
,x2.MoOpens
from litdata x1
left join (select count(distinct loss_exposure_sk) as MoOpens from expo where xpo_origl_open_dt >= (select PriorYrMoBegin from Dates) and xpo_origl_open_dt < (select PriorYrAsOfDate from Dates) and clm_grp_lev_5_dc = 'BI') x2
where LWST_ADD_DT >= (select PriorYrMoBegin from Dates)
    and LWST_ADD_DT < (select PriorYrAsOfDate from Dates)
group by all
)

,LitRateYrPrior as (
select 'BI Lit Rate' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from Dates) as AsOfDate
,cast((Lit_Added/MoOpens) as float(3)) as METRIC_VALUE
from LitCntsYrPrior
)


,LitRateAgg_TOTAL as (
select 'BI Lit Rate' as Metric
,x1.RunDate as RunDate
,x1.AsOfDate as AsOfDate
,round(x1.Metric_Value,3) AS METRIC_VALUE
,cast(x1.Metric_Value-x2.Metric_value as float(3))*100 as MoM
,cast(x1.Metric_Value-x3.Metric_value as float(3))*100 as YoY
from LitRate x1
left join LitRateMoPrior x2 on x1.rundate = x2.rundate
left join LitRateYrPrior x3 on x1.rundate = x3.rundate
)

,closeratio as (
SELECT
    E.FACT_EFFECTIVE_DT AS ACTIONDATE
    , D.WEEK_END_DT AS END_OF_WEEK_DT
    , D.END_OF_MONTH_DT AS END_OF_MONTH
    , L.PNC_LINE_OF_BUS_CD
    , E.CLM_GRP_LEV_5_DC
    , CASE WHEN L.PNC_LINE_OF_BUS_CD IN ('FLD', 'WIN') THEN 'YES' ELSE 'NO' END AS FLOOD_WIND_LOB_IND
    , CASE WHEN YEAR(E.XPO_ORIGL_OPEN_DT) = 1800 AND E.INIT_VER_IND = 'Y' THEN 1 ELSE E.XPO_ORIGL_OPEN_QTY END AS ORIG_OPEN_QTY
    , E.SOURCE_SYSTEM
    , SUM(E.XPO_ORIGL_CLS_QTY) AS ORIGINALCLOSES
    , SUM(ORIG_OPEN_QTY) AS ORIGINALOPENS
    , SUM((CAST(E.xpo_del_qty AS DECIMAL(38,0))) - (CAST(CASE WHEN L.LOSS_SYS_ORIG_CD = 'CLAIMS-PERS-GWCC' AND E.XPO_DEL_QTY > 0 AND                
		E.XPO_ORIGL_CLS_DT > '1800-01-01' and E.FACT_EFFECTIVE_TS >= '2026-01-01' THEN E.XPO_DEL_QTY ELSE 0 END AS DECIMAL(38,0))) ) AS DELETES
    , SUM(E.XPO_REOP_QTY) AS REOPENS
    , SUM(E.XPO_RECL_QTY) AS RECLOSES
    -- , SUM(CASE WHEN E.XPO_DEL_QTY > 0 AND E.XPO_ORIGL_CLS_DT > '1800-01-01' THEN E.XPO_DEL_QTY ELSE 0 END) DELETESWITHCLOSES
    -- , SUM(CASE WHEN E.XPO_DEL_QTY > 0 AND XPO_ORIGL_OPEN_DT = '1800-01-01' THEN E.XPO_DEL_QTY ELSE 0 END) OTHEROPENS

FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE E
INNER JOIN PPNCCWH.CWH_SHARED.DM_DATE D ON E.FACT_EFFECTIVE_DT = D.CALENDAR_DT
INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS L ON E.PNC_LOSS_SK = L.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'

WHERE E.FACT_EFFECTIVE_DT >= DATE(YEAR(CURRENT_DATE)-2 || '-01-01')
    and e.clm_grp_lev_5_dc in ('BI','UMBI')
    and e.fact_effective_dt <= (select AsOfDate from Dates)
GROUP BY ALL
)

,closeratioagg as (
Select 'BI/UMBI Close Ratio' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from dates) as AsOfDate
,cast((select sum(ORIGINALCLOSES + RECLOSES + DELETES) from closeratio where END_OF_MONTH = last_day((select AsOfDate from dates),'month'))/(select sum(ORIGINALOPENS + REOPENS) from closeratio where END_OF_MONTH = last_day((select AsOfDate from dates),'month')) as float(3)) as Metric_VALUE
)

,closeratioagg_YTD as (
Select 'BI/UMBI Close Ratio' as Metric
,(select RunDate from Dates) as RunDate
,(select AsOfDate from dates) as AsOfDate
,cast((select sum(ORIGINALCLOSES + RECLOSES + DELETES) from closeratio where END_OF_MONTH >= (select yrbegin from dates))/(select sum(ORIGINALOPENS + REOPENS) from closeratio where END_OF_MONTH >= (select yrbegin from dates)) as float(3)) as YTD
)

,closeratioagg_mo_prior as (
Select 'BI/UMBI Close Ratio' as Metric
,(select RunDate from Dates) as RunDate
,(select PriorMoAsOfDate from dates) as AsOfDate
,cast((select sum(ORIGINALCLOSES + RECLOSES + DELETES) from closeratio where END_OF_MONTH = (select priormoasofdate from dates))/(select sum(ORIGINALOPENS + REOPENS) from closeratio where END_OF_MONTH = (select priormoasofdate from dates)) as float(3)) as Metric_VALUE
)

,closeratioagg_yr_prior as (
Select 'BI/UMBI Close Ratio' as Metric
,(select RunDate from Dates) as RunDate
,(select PriorYrAsOfDate from dates) as AsOfDate
,cast((select sum(ORIGINALCLOSES + RECLOSES + DELETES) from closeratio where END_OF_MONTH = (select prioryrasofdate from dates))/(select sum(ORIGINALOPENS + REOPENS) from closeratio where END_OF_MONTH = (select prioryrasofdate from dates)) as float(3)) as Metric_VALUE
)

,CloseRatioAgg_TOTAL as (
select 'BI/UMBI Close Ratio' as Metric
,x1.RunDate as RunDate
,x1.AsOfDate as AsOfDate
,x1.Metric_Value as Metric_Value
,cast(x1.Metric_Value-x2.Metric_value as float(3))*100 as MoM
,cast(x1.Metric_Value-x3.Metric_value as float(3))*100 as YoY
,x4.YTD
from CloseRatioAgg x1
left join CloseRatioAgg_Mo_Prior x2 on x1.rundate = x2.rundate
left join CloseRatioAgg_Yr_Prior x3 on x1.rundate = x3.rundate
left join closeratioagg_YTD x4 on x1.rundate = x4.rundate
)
    
 ---------------------------------------------final CTES ---------------------------------------------

, FINAL_INJ_AGG as (

    select 
        'BI/UMBI Paid Severity' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AsOfDate AS ASOFDATE
        , METRIC_VALUE AS METRIC_VALUE
        , MoM AS MOM
        , YoY AS YOY
        , 1 AS ORD
    from paidsevagg_TOTAL
   

    UNION ALL BY NAME

    select 
        'BI/UMBI Paid Severity - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 1 AS ORD
    from paidsevagg_TOTAL
   

    UNION ALL BY NAME

    select 
        'BI/UMBI Orig Open' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AsOfDate AS ASOFDATE
        , Metric_Value AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 2 AS ORD
    from INJURY_OPEN
  

   UNION ALL BY NAME

   select 
        'BI/UMBI Orig Open - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 2 AS ORD
    from INJURY_OPEN
   

   UNION ALL BY NAME

    select 
        'BI/UMBI PEND' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AsOfDate AS ASOFDATE
        , METRIC_VALUE AS METRIC_VALUE
        , MoM AS MOM
        , YoY AS YOY
        , 3 AS ORD
   from INJURY_PEND_TOTAL
  
    
   UNION ALL BY NAME
   
    select 
        'BI/UMBI Close Ratio' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AsOfDate AS ASOFDATE
        , round(METRIC_VALUE*100,1) AS METRIC_VALUE
        , MoM AS MOM
        , YoY AS YOY
        , 4 AS ORD
    from closeratioagg_TOTAL
    

   UNION ALL BY NAME

   select 
        'BI/UMBI Close Ratio - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , ROUND(YTD*100,1) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 4 AS ORD
    from closeratioagg_TOTAL
   

   UNION ALL BY NAME

    select 
       'Staffing' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 5 AS ORD

    UNION ALL BY NAME
    
    SELECT 
        'MSAT' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.AS_OF_DT AS ASOFDATE
        , M.AUTO_MSAT AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 6 AS ORD

    FROM MOM_INJ_MSAT M
    INNER JOIN YOY_INJ_MSAT Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
    

    UNION ALL BY NAME
    
    SELECT 
        'MSAT - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , AUTO_MSAT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 6 AS ORD

    FROM YTD_INJ_MSAT
    

    UNION ALL BY NAME

    select 
       'Quality' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , EOM_DATE AS ASOFDATE
        , LATEST_MONTH_QI_RATING AS METRIC_VALUE
        , MOM_QI_CHANGE AS MOM
        , YOY_QI_CHANGE AS YOY
        , 7 AS ORD
        FROM QI_FINAL_METRICS 
        where CC_L11_GRP = 'Auto Injury'
        

    UNION ALL BY NAME

    select 
       'Quality - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_QI_RATING AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 7 AS ORD
        FROM QI_FINAL_METRICS 
        where CC_L11_GRP = 'Auto Injury' 
        

    UNION ALL BY NAME

    select 
       'Quality - Does Not Meet Rate' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , EOM_DATE AS ASOFDATE
        , LATEST_MONTH_DNM_PERCENT AS METRIC_VALUE
        , MOM_DNM_CHANGE AS MOM
        , YOY_DNM_CHANGE AS YOY
        , 8 AS ORD
        FROM QI_FINAL_METRICS 
        where CC_L11_GRP = 'Auto Injury'
        

    UNION ALL BY NAME

    select 
       'Quality - Does Not Meet Rate - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_DNM_PERCENTAGE AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 8 AS ORD
        FROM QI_FINAL_METRICS where CC_L11_GRP = 'Auto Injury' 
       

    UNION ALL BY NAME

    select 
       'Service (% Meets) - FPI/Early Settle' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , CURRENT_MONTH_MEETS_RATE_PCT AS METRIC_VALUE
        , MOM_CHANGE_PTS AS MOM
        , YOY_CHANGE_PTS AS YOY
        , 9 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Auto Injury' AND QUESTION ='Communication (Service)' 
        

    UNION ALL BY NAME

     select 
       'Service (% Meets) - FPI/Early Settle - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_MEETS_RATE_PCT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 9 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Auto Injury' AND QUESTION ='Communication (Service)'
       

    UNION ALL BY NAME

    select 
       'Manager Intervention (% Meets) - FPI/Early Settle' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , CURRENT_MONTH_MEETS_RATE_PCT AS METRIC_VALUE
        , MOM_CHANGE_PTS AS MOM
        , YOY_CHANGE_PTS AS YOY
        , 10 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Auto Injury' AND QUESTION ='Manager Intervention' 
        

    UNION ALL BY NAME

    select 
       'Manager Intervention (% Meets) - FPI/Early Settle - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_MEETS_RATE_PCT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 10 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Auto Injury' AND QUESTION ='Manager Intervention' 
        

    UNION ALL BY NAME

    SELECT 
        'Complaints MTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 11 AS ORD
        
    -- FROM MOM_INJ_COMPLAINTS M
    -- INNER JOIN YOY_INJ_COMPLAINTS Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))

    UNION ALL BY NAME

    SELECT 
        'COMPLAINTS MTD - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 11 AS ORD

    -- FROM COMPLAINTS
    -- WHERE CC_L11_GRP = 'Injury' 
    --     AND TIME_PERIOD IN ('YEARLY')
    --     AND RPT_DATE IN (
    --         LAST_DAY(CURRENT_DATE, 'year')
    --         )

    UNION ALL BY NAME

    SELECT 
        'Early Settle' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , report_month AS ASOFDATE
        , MTD_Injury_Rate AS METRIC_VALUE
        , MoM_Change AS MOM
        , YoY_Change AS YOY
        , 12 AS ORD
        
    FROM early_settle_Final 
    

    UNION ALL BY NAME

    SELECT 
        'Early Settle - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_Injury_Rate AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 12 AS ORD

    FROM early_settle_Final
    

    UNION ALL BY NAME
    
   SELECT 
        'Atty Rep Rate @ 30' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , report_month AS ASOFDATE
        , MTD_Atty_Rep_Rate AS METRIC_VALUE
        , MoM_Change AS MOM
        , YoY_Change AS YOY
        , 12 AS ORD
        
    FROM Atty_Final_CTE
  

    UNION ALL BY NAME

    SELECT 
        'Atty Rep Rate @ 30 - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_Atty_Rep_Rate AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 12 AS ORD

    FROM Atty_Final_CTE
    

    UNION ALL BY NAME
    
    select  
        'BI Lit Rate' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , ASOFDATE AS ASOFDATE
        , METRIC_VALUE AS METRIC_VALUE
        , MoM AS MOM
        , YoY AS YOY
        , 14 AS ORD
    from litrateagg_TOTAL
    

    UNION ALL BY NAME

    select  
        'Umbrella Orig Open' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , ASOFDATE AS ASOFDATE
        , METRIC_VALUE AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 15 AS ORD
    from UMB_OPEN
    
    
    UNION ALL BY NAME

    select  
        'Umbrella Orig Open - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 15 AS ORD
    from UMB_OPEN
    
    
    UNION ALL BY NAME

    select 
        'Umbrella Pending' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , ASOFDATE AS ASOFDATE
        , Metric_Value AS METRIC_VALUE
        , MOM AS MOM
        , YOY AS YOY
        , 16 AS ORD
    from UMB_PEND_TOTAL
  
    
    )

, FINAL_PROP_AGG AS (

    SELECT 
        'Paid Severity - HO xCAT PD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.END_OF_MONTH AS ASOFDATE
        , M.NET_SEVERITY AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 1 AS ORD
        
    FROM PROP_MOM_NET_SEV_CALC M
    INNER JOIN PROP_YOY_NET_SEV_CALC Y ON M.END_OF_MONTH = Y.END_OF_MONTH AND M.END_OF_MONTH < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
    

    UNION ALL

    SELECT 
        'Paid Severity - HO xCAT PD - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NET_SEVERITY AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 1 AS ORD
        
    FROM PROP_YTD_NET_SEV_YOY
    

    UNION ALL
    
    SELECT 
        'Orig Opens HOM xCAT PD*' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.END_OF_MONTH AS ASOFDATE
        , M.OPENS AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 2 AS ORD

    FROM PROP_MOM_OPENS_CALC M
    INNER JOIN PROP_YOY_OPENS_CALC Y ON M.END_OF_MONTH = Y.END_OF_MONTH AND M.END_OF_MONTH < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
    

    UNION ALL 

        SELECT 
        'Orig Opens HOM xCAT PD* - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL  AS ASOFDATE
        , OPENS AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 2 AS ORD

    FROM PROP_YTD_OPENS_CALC
   

    UNION ALL 
    
    SELECT 
        'Pending All-In' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.AS_OF_DT AS ASOFDATE
        , M.PEND AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 3 AS ORD

    FROM PROP_MOM_PEND_CALC M
    INNER JOIN PROP_YOY_PEND_CALC Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
    

    UNION ALL
    
    SELECT 
        'Pending per Adjuster' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.AS_OF_DT AS ASOFDATE
        , M.PEND_PER AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 4 AS ORD

    FROM PROP_MOM_PEND_PER_ADJ_CALC M
    INNER JOIN PROP_YOY_PEND_PER_ADJ_CALC Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
  

    UNION ALL 

    SELECT 
        'HOM xCAT Close Ratio' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.END_OF_MONTH AS ASOFDATE
        , M.Close_Ratio AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 5 AS ORD

    FROM PROP_MOM_CR_CALC M
    INNER JOIN PROP_YOY_CR_CALC Y ON M.END_OF_MONTH = Y.END_OF_MONTH AND M.END_OF_MONTH < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
   

    UNION ALL 
    
    SELECT 
        'HOM xCAT Close Ratio - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , round(Close_Ratio*100,1) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 5 AS ORD

    FROM PROP_YTD_CR_CALC
   
    GROUP BY ALL

    UNION ALL

    select 
       'Staffing' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 6 AS ORD
    
    UNION ALL

    SELECT 
        'MSAT' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.AS_OF_DT AS ASOFDATE
        , M.PROP_MSAT AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 7 AS ORD

    FROM MOM_PROP_MSAT M
    INNER JOIN YOY_PROP_MSAT Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
    

    UNION ALL
    
    SELECT 
        'MSAT - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , PROP_MSAT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 7 AS ORD

    FROM YTD_PROP_MSAT
    
    

    UNION ALL

    SELECT 
       'Quality' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , EOM_DATE AS ASOFDATE
        , LATEST_MONTH_QI_RATING AS METRIC_VALUE
        , MOM_QI_CHANGE AS MOM
        , YOY_QI_CHANGE AS YOY
        , 8 AS ORD 
        FROM QI_FINAL_METRICS 
        where CC_L11_GRP = 'Property' 

    UNION ALL

    SELECT 
       'Quality - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_QI_RATING AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 8 AS ORD
        FROM QI_FINAL_METRICS 
        where CC_L11_GRP = 'Property'

    UNION ALL

    SELECT 
       'Quality Does Not Meet Rate' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , EOM_DATE AS ASOFDATE
        , LATEST_MONTH_DNM_PERCENT AS METRIC_VALUE
        , MOM_DNM_CHANGE AS MOM
        , YOY_DNM_CHANGE AS YOY
        , 9 AS ORD
         FROM QI_FINAL_METRICS 
         where CC_L11_GRP = 'Property'

    UNION ALL

    SELECT 
       'Quality Does Not Meet Rate - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_DNM_PERCENTAGE AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 9 AS ORD
             FROM QI_FINAL_METRICS 
             where CC_L11_GRP = 'Property'

    UNION ALL

    SELECT 
       'Service/Comms (% Meets)' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , CURRENT_MONTH_MEETS_RATE_PCT AS METRIC_VALUE
        , MOM_CHANGE_PTS AS MOM
        , YOY_CHANGE_PTS AS YOY
        , 10 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Property' AND QUESTION ='Communication (Service)' 
        

    UNION ALL

    SELECT 
       'Service/Comms (% Meets) - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_MEETS_RATE_PCT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 10 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Property' AND QUESTION ='Communication (Service)' 
        

    UNION ALL

    SELECT 
       'Manager Intervention (% Meets)' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , CURRENT_MONTH_MEETS_RATE_PCT AS METRIC_VALUE
        , MOM_CHANGE_PTS AS MOM
        , YOY_CHANGE_PTS AS YOY
        , 11 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Property' AND QUESTION ='Manager Intervention' 
        

    UNION ALL BY NAME

     SELECT 
       'Manager Intervention (% Meets) - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_MEETS_RATE_PCT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 11 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Property' AND QUESTION ='Manager Intervention'
        

    UNION ALL BY NAME

    SELECT 
        'Complaints MTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 12 AS ORD
        
    -- FROM MOM_PROP_COMPLAINTS M
    -- INNER JOIN YOY_PROP_COMPLAINTS Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))

    UNION ALL

    SELECT 
        'Complaints MTD - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 12 AS ORD

    -- FROM COMPLAINTS
    -- WHERE CC_L11_GRP = 'Property' 
    --     AND TIME_PERIOD IN ('YEARLY')
    --     AND RPT_DATE IN (
    --         LAST_DAY(CURRENT_DATE, 'year')
    --         )

    UNION ALL

    SELECT 
        'Open to Pay' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.AS_OF_DT AS ASOFDATE
        , M.OPEN_TO_PAY_CT AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 13 AS ORD

    FROM MOM_OTP_CALC M
    INNER JOIN YOY_OTP_CALC Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
   

    UNION ALL 
    
    SELECT 
        'Open to Pay - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , M.OPEN_TO_PAY_CT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 13 AS ORD
        
    FROM YTD_OTP_CALC M
    

    UNION ALL
    
    SELECT 
        'Open to Close' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.AS_OF_DT AS ASOFDATE
        , M.OPEN_TO_CLOSE_CT AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 14 AS ORD

    FROM MOM_OTC_CALC M
    INNER JOIN YOY_OTC_CALC Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
    

    UNION ALL 

    SELECT 
        'Open to Close - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , M.OPEN_TO_CLOSE_CT AS METRIC_VALUE
        , NULL AS YOY
        , NULL AS MOM
        , 14 AS ORD

    FROM YTD_OTC_CALC M
   

    UNION ALL

    SELECT
        'Estimate Value' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 15 AS ORD
    
    UNION ALL

    SELECT
        'Estimate Value - Water Only' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 16 AS ORD
    
    UNION ALL

    SELECT *, 17 AS ORD
    
    FROM MOM_CA_ALE_CALC
   

    UNION ALL 
    
    SELECT *, 17 AS ORD
    
    FROM MOM_Other_CALC
   

    UNION ALL 
    
    SELECT *, 17 AS ORD
    
    FROM YTD_CA_ALE_CALC
   

    UNION ALL 
    
    SELECT *, 17 AS ORD
    
    FROM YTD_Other_ALE_CALC
   


)

, FINAL_xINJ_AGG AS (

    SELECT 
        'Paid Severity' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , LST_DT AS ASOFDATE
        , Paid_severity_Metric AS METRIC_VALUE
        , MoM_Change_Pct_PdSvty AS MOM
        , YoY_Change_Pct_PdSvty AS YOY
        , 1 AS ORD
        
    FROM Main_logic_PaidSvty_opOrg
    
    
    UNION ALL

    SELECT 
        'Paid Severity - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , LST_DT AS ASOFDATE
        , ytd_PdSvty AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 1 AS ORD
        
    FROM Main_logic_PaidSvty_opOrg
    
    
    UNION ALL
    
    SELECT 
        'Orig Opens' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , LST_DT AS ASOFDATE
        , Org_Open_Metric AS METRIC_VALUE
        , MoM_Change_Pct_OgOp AS MOM
        , YoY_Change_Pct_OgOp AS YOY
        , 2 AS ORD

    FROM Main_logic_PaidSvty_opOrg
    

    UNION ALL 

    SELECT 
        'Orig Opens - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , LST_DT  AS ASOFDATE
        , ytd_OrgOpen AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 2 AS ORD

    FROM Main_logic_PaidSvty_opOrg
   

    UNION ALL 
    
    SELECT 
        'Pending' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , Pending_Metric AS METRIC_VALUE
        , MoM_Change_xinj_Pend AS MOM
        , YoY_Change_xinj_Pend AS YOY
        , 3 AS ORD

    FROM final_pending_Calc_xninj
    
    
    UNION ALL

    SELECT 
        'Pending - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , Null AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 3 AS ORD

    FROM final_pending_Calc_xninj
    

    UNION ALL
    
    -- SELECT 
    --     'PEND PER ADJUSTER' AS METRIC
    --     , CAST(CURRENT_DATE AS DATE) as RunDate
    --     , M.AS_OF_DT AS ASOFDATE
    --     , M.PEND_PER AS METRIC_VALUE
    --     , M.MoM_Pct_Chng AS MOM
    --     , Y.YoY_Pct_Chng AS YOY
    --     , 4 AS ORD

    -- FROM xINJ_MOM_PEND_PER_ADJ_CALC M
    -- INNER JOIN xINJ_YOY_PEND_PER_ADJ_CALC Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1));

    SELECT 
        'Close Ratio' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , END_OF_MONTH AS ASOFDATE
        , Close_Ratio AS METRIC_VALUE
        , MoM_Change AS MOM
        , YoY_Change AS YOY
        , 4 AS ORD

    FROM final_closeRatio_xinj 
    where LOB ='xINJ' 

    UNION ALL 
    
    SELECT 
        'Close Ratio - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTD_Close_Ratio*100 AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 4 AS ORD

    FROM final_closeRatio_xinj 
    where LOB ='xINJ' 

    UNION ALL

    SELECT 
       'Staffing' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 5 AS ORD
    
    UNION ALL

    SELECT 
        'MSAT' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , M.AS_OF_DT AS ASOFDATE
        , M.AUTO_MSAT AS METRIC_VALUE
        , M.MoM_Pct_Chng AS MOM
        , Y.YoY_Pct_Chng AS YOY
        , 6 AS ORD

    FROM MOM_xINJ_MSAT M
    INNER JOIN YOY_xINJ_MSAT Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))
    

    UNION ALL
    
    SELECT 
        'MSAT - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , AUTO_MSAT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 6 AS ORD

    FROM YTD_xINJ_MSAT
   

    UNION ALL

    SELECT 
       'Quality' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , EOM_DATE AS ASOFDATE
        , LATEST_MONTH_QI_RATING AS METRIC_VALUE
        , MOM_QI_CHANGE AS MOM
        , YOY_QI_CHANGE AS YOY
        , 7 AS ORD
        FROM QI_FINAL_METRICS 
        where CC_L11_GRP = 'Auto Non-Injury' 
        

    UNION ALL

     SELECT 
       'Quality - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , EOM_DATE AS ASOFDATE
        , YTD_QI_RATING AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 7 AS ORD
        FROM QI_FINAL_METRICS 
        where CC_L11_GRP = 'Auto Non-Injury' 
        

    UNION ALL

    SELECT 
       ' Quality Does Not Meet Rate' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , EOM_DATE AS ASOFDATE
        , LATEST_MONTH_DNM_PERCENT AS METRIC_VALUE
        , MOM_DNM_CHANGE AS MOM
        , YOY_DNM_CHANGE AS YOY
        , 8 AS ORD
        FROM QI_FINAL_METRICS where CC_L11_GRP = 'Auto Non-Injury' 

    UNION ALL

     SELECT 
       ' Quality Does Not Meet Rate - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , EOM_DATE AS ASOFDATE
        , YTD_DNM_PERCENTAGE AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 8 AS ORD
        FROM QI_FINAL_METRICS 
        where CC_L11_GRP = 'Auto Non-Injury' 

    UNION ALL

    SELECT 
       'Service/Comms (% Meets)' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , CURRENT_MONTH_MEETS_RATE_PCT AS METRIC_VALUE
        , MOM_CHANGE_PTS AS MOM
        , YOY_CHANGE_PTS AS YOY
        , 9 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Auto Non-Injury' AND QUESTION ='Communication (Service)' 
        

    UNION ALL

    SELECT 
       'Service/Comms (% Meets) - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , YTD_MEETS_RATE_PCT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 9 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Auto Non-Injury' AND QUESTION ='Communication (Service)'
        

    UNION ALL

    SELECT 
       'Manager Intervention (% Meets)' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , CURRENT_MONTH_MEETS_RATE_PCT AS METRIC_VALUE
        , MOM_CHANGE_PTS AS MOM
        , YOY_CHANGE_PTS AS YOY
        , 10 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Auto Non-Injury' AND QUESTION ='Manager Intervention' 
        

    UNION ALL

     SELECT 
       'Manager Intervention (% Meets) - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_DT AS ASOFDATE
        , YTD_MEETS_RATE_PCT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 10 AS ORD
        from Service_Comms_Final 
        WHERE LOB = 'Auto Non-Injury' AND QUESTION ='Manager Intervention' 
        

    UNION ALL

    SELECT 
        'Complaints' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 11 AS ORD
        
    -- FROM MOM_xINJ_COMPLAINTS M
    -- INNER JOIN YOY_xINJ_COMPLAINTS Y ON M.AS_OF_DT = Y.AS_OF_DT AND M.AS_OF_DT < DATE_TRUNC('month', ADD_MONTHS(CURRENT_DATE, 1))

    UNION ALL


    SELECT 
        'Complaints - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , NULL AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 11 AS ORD

    -- FROM COMPLAINTS
    -- WHERE CC_L11_GRP = 'Auto NINJ' 
    --     AND TIME_PERIOD IN ('YEARLY')
    --     AND RPT_DATE IN (
    --         LAST_DAY(CURRENT_DATE, 'year')
    --         )

    UNION ALL

    SELECT 
       'TCOR' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , Report_Month AS ASOFDATE
        , CurrentMonth_TCOR AS METRIC_VALUE
        , MoM_Change_Pct AS MOM
        , YoY_Change_Pct AS YOY
        , 12 AS ORD
        FROM final_tcor_Calc
        

    UNION ALL

     SELECT 
       'TCOR - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , Report_Month AS ASOFDATE
        , YTD_TCOR AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 12 AS ORD
        FROM final_tcor_Calc
        

    UNION ALL
   
    SELECT 
        'Rental Days' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , Report_Month AS ASOFDATE
        , MTD_Avg_Billed_Days AS METRIC_VALUE
        , MoM_Change AS MOM
        , YoY_Change AS YOY
        , 13 AS ORD

    FROM Final_Rental_day_Calc_RD 
    

    UNION ALL
    
    SELECT 
        'Rental Days - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , Report_Month AS ASOFDATE
        , YTD_Avg_Billed_Days AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 13 AS ORD
    FROM Final_Rental_day_Calc_RD
   

    UNION ALL

    SELECT 
        'Cycle Time (FNOL to Est. Non-STARS)' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , report_month AS ASOFDATE
        , MTD_Avg_Cycle_Time AS METRIC_VALUE
        , MoM_Change AS MOM
        , YoY_Change AS YOY
        , 14 AS ORD

    FROM Final_Cycle_Time_Calc
   

    UNION ALL
    
    SELECT 
        'Cycle Time (FNOL to Est. Non-STARS) - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , report_month AS ASOFDATE
        , YTD_Avg_Cycle_Time AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 14 AS ORD
    FROM Final_Cycle_Time_Calc
    

    UNION ALL 

    SELECT 
       'STARS %' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , ACTIVITY_MONTH AS ASOFDATE
        , STARS_PCT AS METRIC_VALUE
        , MOM_CHANGE_PP AS MOM
        , YOY_CHANGE_PP AS YOY
        , 15 AS ORD
        from Final_STAR_Calc
      

    UNION ALL 

    SELECT 
       'STARS % - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , ACTIVITY_MONTH AS ASOFDATE
        , YTD_STARS_PCT AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 15 AS ORD
        from Final_STAR_Calc
        

    UNION ALL 

    SELECT 
        'Salvage Recov' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_MO_END_DT AS ASOFDATE
        , Net_salvage_pct AS METRIC_VALUE
        , MoMChange AS MOM
        , YoYChange AS YOY
        , 16 AS ORD

    FROM Salvage_final_Calculation
    
    
    UNION ALL
    
    SELECT 
        'Salvage Recov - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , AS_OF_MO_END_DT AS ASOFDATE
        , Round(YTD_SALVAGE,1) AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 16 AS ORD
    FROM Salvage_final_Calculation
    

    UNION ALL 

    SELECT 
       'Subro Recov' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , mo_end_dt AS ASOFDATE
        , Subro_Metric AS METRIC_VALUE 
        , MoMChange AS MOM
        , YoYChange AS YOY
        , 17 AS ORD
    from Subro_final_Metric
    
    
    UNION ALL 

    SELECT 
       'Subro Recov - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , mo_end_dt AS ASOFDATE
        , Round(YTDNetSubro_pct,1) AS METRIC_VALUE 
        , NULL AS MOM
        , NULL AS YOY
        , 17 AS ORD
    from Subro_final_Metric
    
    
    UNION ALL 

    SELECT 
       'Total Loss % - Comp/Coll' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , CLOS_DT AS ASOFDATE
        , Total_loss AS METRIC_VALUE
        , MoMChange AS MOM
        , YoYChange AS YOY
        , 18 AS ORD
        from final_Totloss_Calc
        
        

    UNION ALL
    SELECT 
       'Total Loss % - Comp/Coll - YTD' AS METRIC
        , CAST(CURRENT_DATE AS DATE) as RunDate
        , NULL AS ASOFDATE
        , YTDNetTotLoss_pct AS METRIC_VALUE
        , NULL AS MOM
        , NULL AS YOY
        , 18 AS ORD
        from final_Totloss_Calc
        
       
)


SELECT *
FROM (
    
    SELECT *, 'INJ' AS SLIDE
    FROM FINAL_INJ_AGG

    UNION ALL

    SELECT *, 'PROP' AS SLIDE
    FROM FINAL_PROP_AGG

   UNION ALL
    
    SELECT *, 'xINJ' AS SLIDE
    FROM FINAL_xINJ_AGG

)
ORDER BY SLIDE, ORD

