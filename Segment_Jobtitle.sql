-- alter session set rows_per_resultset=0; 144654
------- AKA PENDING.CSV ----
/*
PURPOSE: FOR EACH CLAIM WITH AN E2E SURVEY, AGGREGATE OPERATIONAL METRICS (EX. PENDING PER ADJ) THAT OCCURRED AT THE TIME OF THE CLAIM FROM FNOL TO FCWP.
*/
SET START_DT = DATE('2026-08-01'); 
SET END_DT = CURRENT_DATE::DATE;
--create or replace temporary table pend as ( 
WITH MSAT AS ( --- START OF MSAT ----
    --AUTO_MSAT
        SELECT 
        SURVEY_RESPONSE_ID
        ,DATE(SURVEY_RECORDED_CT_TS) AS SURVEY_RECORDED_CT_DT
        ,DATE_TRUNC(MONTH,SURVEY_RECORDED_CT_TS::DATE) AS SURVEY_MONTH
        --,DATE_TRUNC(MONTH,L.LOSS_ORIGL_OPEN_TS::DATE) AS OPEN_MONTH
        ,CONCAT(CLM_COMB_MBR_NM,'-',CLM_COMB_RPRT_SEQ_ID) as MSAT_CLAIM_NUMBER
        ,case when AC_Q1_STFY_USAA_AUTO_CLM_NR IS NOT NULL AND AC_Q1_STFY_USAA_AUTO_CLM_NR >8 then 1 else 0 end as TTB_experience_ind 
        ,case when AC_OVRL_AU_ADJ_MSAT_NR IS NOT NULL AND AC_OVRL_AU_ADJ_MSAT_NR >8 then 1 else 0 end as TTB_adj_msat_ind
        ,WRK_PRTY_WRK_PRTY_ID AS MSAT_WRK_PRTY_ID
        ,WRK_PRTY_JOB_DESC_TXT
        ,WRK_PRTY_DEPT_NM
        ,WRK_PRTY_DIRECTOR_DEPT_NM
        ,SURVEY_NM
        ,CLM_COMB_MBR_NM AS MSAT_MEMBER_NR
        ,CLM_COMB_EMP_ID
        ,ROUND(CLM_COMB_CLM_LOSS_ID) AS MSAT_PNC_LOSS_SK
        ,CLM_COMB_RPRT_SEQ_ID AS MSAT_LOSS_RPT_SEQ_NR
        ,DATE(CLM_COMB_LOSS_TS) AS MSAT_DOL
        ,DATE(CLM_COMB_RPT_TS) AS MSAT_FNOL_DT
        ,CLM_COMB_CAT_ID AS MSAT_CAT_IN
        ,case when CLM_COMB_INJ_IND = 'Y' then 'Injury' else 'Non-Injury' end as MSAT_INJ_IND
        ,case when CLM_COMB_TOTAL_LOSS_IND = 'Y' then 'Total Loss' when CLM_COMB_TOTAL_LOSS_IND ='N' then 'Repairable' else 'N/A' end as MSAT_TTL_IND
        ,LOSS_CTGY_NM
    
        FROM IPENTPNCMSATSD.CUSTFEEDBACK_TO_PNC.SV_AUTO_CLAIMS
        WHERE YEAR(DATE(SURVEY_RECORDED_CT_TS)) >= year($START_DT)
    
    UNION
    
    --PROPERTY_MSAT 
        SELECT 
        SURVEY_RESPONSE_ID
        ,DATE(SURVEY_RECORDED_CT_TS) AS SURVEY_RECORDED_CT_DT
        ,DATE_TRUNC(MONTH,SURVEY_RECORDED_CT_TS::DATE) AS SURVEY_MONTH
        --,DATE_TRUNC(MONTH,L.LOSS_ORIGL_OPEN_TS::DATE) AS OPEN_MONTH
        ,CONCAT(CLM_PROP_MBR_NR_NM,'-',CLM_PROP_LOSS_RPT_SEQ_NR) as MSAT_CLAIM_NUMBER
        ,case when PC_Q1_PROP_MBR_STFY_NR IS NOT NULL AND PC_Q1_PROP_MBR_STFY_NR >8 then 1 else 0 end as TTB_experience_ind 
        ,case when PC_Q5_USAA_ADJ_MBR_STFY_NR IS NOT NULL AND PC_Q5_USAA_ADJ_MBR_STFY_NR >8 then 1 else 0 end as TTB_adj_msat_ind
        ,WRK_PRTY_WRK_PRTY_ID AS MSAT_WRK_PRTY_ID --EMP_EMP_ID
        ,WRK_PRTY_JOB_DESC_TXT
        ,WRK_PRTY_DEPT_NM
        ,WRK_PRTY_DIRECTOR_DEPT_NM
        ,SURVEY_NM
        ,CLM_PROP_MBR_NR_NM AS MSAT_MEMBER_NR
        ,CLM_PROP_EMPL_ID --CLAIM_PROPERTY_EMP_ID
        ,ROUND(CLM_PROP_CLM_LOSS_ID) AS MSAT_PNC_LOSS_SK
        ,CLM_PROP_LOSS_RPT_SEQ_NR AS MSAT_LOSS_RPT_SEQ_NR
        ,DATE(CLM_PROP_LOSS_TS_TXT) AS MSAT_DOL
        ,DATE(CLM_PROP_RPT_DT_TS_TXT) AS MSAT_FNOL_DT
        ,CLM_PROP_CAT_EVENT_CD AS MSAT_CAT_IN
        ,'' AS MSAT_INJ_IND
        ,'' AS MSAT_TTL_IND
        ,'' AS LOSS_CTGY_NM
        
        FROM IPENTPNCMSATSD.CUSTFEEDBACK_TO_PNC.SV_PROPERTY_CLAIMS
        WHERE YEAR(DATE(SURVEY_RECORDED_CT_TS)) >= year($START_DT)
) --------- END OF MSAT ---------

, pending AS ( ----- PENDING EXPOSURES -----
        SELECT
            AS_OF_DT
            , P_MNTH_START_DAY
            , WORKER_PARTY_ID
            , SUM(EXP_PENDING_QTY) XPO_PENDING
            --, COUNT(distinct LOSS_EXPOSURE_SK) OVER (PARTITION BY P_MNTH_START_DAY, WORKER_PARTY_ID) ADJ_PENDING_CNT
        FROM
            (SELECT
                  P.AS_OF_DT --P_Date
                , DATE_TRUNC(MONTH,P.AS_OF_DT::DATE) AS P_MNTH_START_DAY
                , WRK.WORKER_PARTY_ID AS WORKER_PARTY_ID
                --, wrk.job_title_dc
                , E.LOSS_EXPOSURE_SK
                , P.XPO_PND_QTY AS EXP_PENDING_QTY
            
            FROM PPNCCWH.CWH_CLAIMS_NRT.FC_LOSS_EXPOSURE_PEND_DAY P
            JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE E ON E.LOSS_EXPOSURE_VER_SK = P.LOSS_EXPOSURE_VER_SK
            JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS L ON L.PNC_LOSS_SK = P.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'
            LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WRK ON RIGHT(E.XPO_OWN_EMP_NR, 5) = WRK.WORKER_PARTY_ID AND E.FACT_EFFECTIVE_TS >= WRK.VALID_FROM_TS AND E.FACT_EFFECTIVE_TS < WRK.VALID_TO_TS 
            WHERE 1=1
                AND DATE(P.AS_OF_DT) >= $START_DT
                --AND MONTH_END_IND= 'Y'
            group by all
        )
        group by all
    )
------- START OF EXPOSURES ---------
, EXPOSURES_PRE AS (
    SELECT 
        E.FACT_EFFECTIVE_DT
        , E.LOSS_EXPOSURE_SK
        , E.PNC_LOSS_SK
        , E.XPO_INS_SPF_CNP_DC
        , E.CLM_GRP_LEV_4_DC
        , E.XPO_OWN_EMP_NR AS EMP_NR
        , E.XPO_ORIGL_OPEN_QTY AS ORIG_OPENS
        , E.XPO_REOP_QTY AS REOPENS
        , E.XPO_ORIGL_CLS_QTY AS ORIG_CLOSES
        , E.XPO_RECL_QTY AS RECLOSES
        , E.XPO_EMP_TRNF_QTY AS TRANSFER_INS
        , E.XPO_DEL_QTY AS DELETES
        , 0 AS TRANSFER_OUTS
    
    FROM PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE E 
    LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR ON E.XPO_OWN_EMP_NR = WR.WORKER_PARTY_ID
        AND E.FACT_EFFECTIVE_DT >= WR.VALID_FROM_TS
        AND E.FACT_EFFECTIVE_DT < WR.VALID_TO_TS
    INNER JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE EC ON E.LOSS_EXPOSURE_SK = EC.LOSS_EXPOSURE_SK AND EC.CUR_VER_IND = 'Y'
        AND EC.XPO_HNDL_STAT_DC <> 'IDENTIFIED IN ERROR'
    
    WHERE E.FACT_EFFECTIVE_DT >= $START_DT
        AND (E.XPO_ORIGL_OPEN_QTY > 0 OR E.XPO_ORIGL_CLS_QTY > 0 OR E.XPO_EMP_TRNF_QTY > 0 OR E.XPO_REOP_QTY > 0 OR E.XPO_RECL_QTY > 0 OR E.XPO_DEL_QTY > 0)
        AND EC.XPO_ORIGL_OPEN_DT <> '1800-01-01' -- REMOVING TO EXCLUDE OPC

    UNION ALL

    SELECT 
        E.FACT_EFFECTIVE_DT
        , E.LOSS_EXPOSURE_SK
        , E.PNC_LOSS_SK
        , E.XPO_INS_SPF_CNP_DC
        , E.CLM_GRP_LEV_4_DC
        , E.XPO_PRV_OWNR_EMP_NR AS EMP_NR
        , 0 AS ORIG_OPENS
        , 0 AS REOPENS
        , 0 AS ORIG_CLOSES
        , 0 AS RECLOSES
        , 0 AS TRANSFER_INS
        , 0 AS DELETES
        , 1 AS TRANSFER_OUTS 
    
    FROM PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE E 
    LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR ON E.XPO_PRV_OWNR_EMP_NR = WR.WORKER_PARTY_ID
        AND E.FACT_EFFECTIVE_DT >= WR.VALID_FROM_TS
        AND E.FACT_EFFECTIVE_DT < WR.VALID_TO_TS
    INNER JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE EC ON E.LOSS_EXPOSURE_SK = EC.LOSS_EXPOSURE_SK AND EC.CUR_VER_IND = 'Y'
        AND EC.XPO_HNDL_STAT_DC <> 'IDENTIFIED IN ERROR'
    
    WHERE E.FACT_EFFECTIVE_DT >= $START_DT
        AND E.XPO_EMP_TRNF_QTY > 0
        AND EC.XPO_ORIGL_OPEN_DT <> '1800-01-01' -- REMOVING TO EXCLUDE OPC
)

, EXPOSURES AS (
SELECT 
        E.FACT_EFFECTIVE_DT AS_OF_DT
        , DATE_TRUNC(MONTH,E.FACT_EFFECTIVE_DT::DATE) AS TRNF_MNTH_START_DAY
        , E.EMP_NR
        , SUM(ORIG_OPENS) AS ORIG_OPENS
        , SUM(REOPENS) AS REOPENS
        , SUM(ORIG_CLOSES) AS ORIG_CLOSES
        , SUM(RECLOSES) AS RECLOSES
        , SUM(TRANSFER_INS) AS TRANSFER_INS
        , SUM(TRANSFER_OUTS) AS TRANSFER_OUTS
        , SUM(DELETES) AS DELETES
    
    FROM EXPOSURES_PRE E
    GROUP BY ALL
)
----------- END OF EXPOSURES ---------

, QUALITY AS ( --- START OF QUALITY ---
        
        -------- START OF QUALITY AUDIT DATA ---------
        WITH AUDIT AS (
            SELECT * FROM PPNCSRC.CLM_DGTL.CARS_AUDIT
            QUALIFY ROW_NUMBER() OVER (PARTITION BY ID ORDER BY LASTMODIFIEDDATE_TS DESC) = 1
        )
        
        , AUDIT_DATASET AS (
            SELECT * FROM PPNCSRC.CLM_DGTL.CARS_AUDIT_DATASET
            QUALIFY ROW_NUMBER() OVER (PARTITION BY ID ORDER BY LASTMODIFIEDDATE_TS DESC) = 1
        )
        
        , AUDIT_FILE AS (
            SELECT 
                CAF.*
                , LOSS.PNC_LOSS_SK
                , LOSS.REC_SYS_ORIG_CD 
            FROM PPNCSRC.CLM_DGTL.CARS_AUDIT_FILE CAF
            INNER JOIN PPNCSAM.RPT_CLAIMS.FC_RPT_CLM_CMPLI_AUDIT ADT ON ADT.AUDIT_FILE_SYS_ID = CAF.ID
            -- left join here bc losing surveys 
            LEFT JOIN (SELECT PNC_LOSS_SK, REC_SYS_ORIG_CD, NI_MBR_NR, LOSS_RPT_SEQ_NR, CUR_VER_IND
             FROM PPNCCWH.CWH_CLAIMS.CV_LOSS)
             LOSS ON ADT.NI_MBR_NR = LOSS.NI_MBR_NR AND ADT.LOSS_RPT_NR = LOSS.LOSS_RPT_SEQ_NR AND LOSS.CUR_VER_IND = 'Y'
            QUALIFY ROW_NUMBER() OVER (PARTITION BY ID ORDER BY LASTMODIFIEDDATE_TS DESC) = 1
        )
        
        , CLM_AUDIT AS (
            SELECT
                  AUDIT.NAME AS AUDIT_NM
                , AUDIT_FILE.DATE_AUDITED__C AS AUDIT_AS_OF_DT
                , AUDIT_FILE.PNC_LOSS_SK
                , AUDIT_FILE.REC_SYS_ORIG_CD
                , LPAD(AUDIT_FILE.MEMBER_NUMBER__C::VARCHAR,'9', '0') AS NI_MBR_NR
                , AUDIT_FILE.LR_NUMBER__C AS LOSS_RPT_NR
                , AUDIT_DATASET.DATA_DATE__C AS AUDIT_DATA_DT
                , AUDIT_FILE.NAME AS AUDIT_FILE_ID
                , AUDIT_DATASET.DATA_DESCRIPTION__C AS AUDIT_DATA_DSC_TXT
                , AUDIT.AUDIT_TYPE__C AS AUDIT_TYPE_NM
                , AUDIT.LOB__C AS CLM_PRCS_AREA_NM
                , AUDIT_FILE.ADJUSTER_FULL_NAME__C AS ADJUSTER_NM
                , RIGHT(UPPER(AUDIT_FILE.AUDITED_MSR_EMPLOYEE_ID__C),5) AS EMPLOYEE_ID   
                , AUDIT_FILE.AUDITED_MSR_UNIT_MST__C AS MST_GROUP_NAME
                , CASE WHEN AUDIT_FILE.FOCUS__C = TRUE THEN 'Y' ELSE 'N' END AS AUDIT_FILE_FOCUS_AREA_IND
                , CASE WHEN AUDIT.REPORTABLE__C = TRUE THEN 'Y' ELSE 'N' END AS AUDIT_RPT_IND
                , AUDIT_DATASET.REPORTABLE_DATE__C AS AUDIT_RPT_DT
                , CASE WHEN AUDIT_FILE.FILE_COMPLETE__C = TRUE THEN 'Y' ELSE 'N' END AS AUDIT_FILE_COMPL_IND
                , CASE WHEN AUDIT_FILE.FILE_DISQUALIFIED__C = TRUE THEN 'Y' ELSE 'N' END AS AUDIT_FILE_DISQL_IND
                , CASE WHEN AUDIT.IS3RDPARTYVENDORAUDIT__C = TRUE THEN 'Y' ELSE 'N' END AS XTRL_VEND_AUDIT_IND
                , CASE WHEN AUDIT_FILE.SHADOW_FLAG__C = TRUE THEN 'Y' ELSE 'N' END AS AUDIT_FILE_SHDW_IND
                , CASE WHEN AUDIT_FILE.FOLLOWUP_FLAG__C = TRUE THEN 'Y' ELSE 'N' END AS FOLW_UP_FLG_IND
                , CASE WHEN AUDIT.MSR_QUALITY_INDEX__C = TRUE THEN 'Y' ELSE 'N' END AS QLTY_INDX_IND
                , IFF(AUDIT_FILE.REPLICABLE__C = TRUE, 1, 0) AS RPLC_RTNG_QTY
                , IFF(AUDIT_FILE.NON_REPLICABLE__C = TRUE, 1, 0) AS NON_RPLC_RTNG_QTY
                , IFF(AUDIT_FILE.DOES_NOT_MEET__C = TRUE, 1, 0) AS DOES_NOT_MEET_RTNG_QTY
                , CASE WHEN AUDIT_NM ILIKE ('%QIQA%') THEN 'QIQA' --- OFFICIAL QUALITY INDEX
                    WHEN AUDIT_NM ILIKE ('%QFR%') THEN 'QFR' --- MANAGER QUALITY FILE REVIEW 
                    WHEN AUDIT_NM ILIKE ('%QI%CQ%') THEN 'QI CQ' -- OFFICIAL QUALITY INDEX CALL QUALITY 
                    WHEN AUDIT_NM ILIKE ('%MCQ%') THEN 'MCQ' -- MANAGER CALL QUALITY
                    ELSE NULL
                    END AS AUDIT_NAME
                                    
            FROM AUDIT
            INNER JOIN AUDIT_DATASET ON AUDIT_DATASET.AUDIT__C = AUDIT.ID
            INNER JOIN AUDIT_FILE ON AUDIT_FILE.AUDIT_DATASET__C = AUDIT_DATASET.ID
            --LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR ON EMPLOYEE_ID = WR.WORKER_PARTY_ID AND AUDIT_AS_OF_DT >= WR.VALID_FROM_TS AND AUDIT_AS_OF_DT < WR.VALID_TO_TS
    
            WHERE YEAR(AUDIT_AS_OF_DT) >= year($START_DT)
                AND AUDIT_FILE_DISQL_IND = 'N'
                AND AUDIT_FILE_SHDW_IND = 'N'
                --AND AUDIT_FILE_FOCUS_AREA_IND = 'N' --INCLUDING FILE FOCUS AREA IND = 'Y' AFTER CONSULTING WITH MICHAEL BURKE.
                AND FOLW_UP_FLG_IND = 'N'
                AND AUDIT_FILE_COMPL_IND = 'Y'
                AND XTRL_VEND_AUDIT_IND = 'N'
                AND not (AUDIT_NM iLIKE ANY ('%CALIBRATION%','%CERTIFICATION%', '%TEST%', '%VALIDATION%', '%L&D%', '%DIAG%')) 
                AND NOT (AUDIT_NM ILIKE ANY ('%SUBROGATION%', '%INTERNATIONAL%', '%ALACRITY%', '%ALLCAT%', '%DAVIES%', '%CRAWFORD%', '%SIU%', '%GLASS & ROAD%', '%LITIGATION%')) -- INCLUDE INJURY****
             -- QIQA -- OFFICIAL QUALITY INDEX , QFR -- MANAGER EQUIVALENT OF QIQA 
             -- QI CQ -- OFFICIAL CALL QUALITY , MCQ -- MANAGER QUALITY CALL
            HAVING AUDIT_NAME IN ('QIQA') -- DO NOT CARE ABOUT OTHER AUDITS
             
            )
            ------------ END OF QUALITY AUDIT DATA -------------
        select * from CLM_AUDIT
)

, hoursworked AS (
        SELECT 
            REPORTING_PERIOD_BEGIN AS_OF_DT
            ,WORKER_PARTY_ID
            ,HW_MNTH_START_DAY
            ,SUM(WORKHOURS_TOTAL)AS WORKHOURS_TOTAL_DAY
        FROM (
            SELECT
            WORKER_PARTY_ID
            ,REPORTING_PERIOD_BEGIN
            ,DATE_TRUNC(MONTH,REPORTING_PERIOD_BEGIN::DATE) AS HW_MNTH_START_DAY
            ,SUM(UNITS_APPROVED) AS WORKHOURS_TOTAL
            FROM IPENTPNCENTERPRISE.ENTHR_TO_PNC.SV_M_CWF_FC_TIME_OFF_PNC AS TIME_OFF_PNC
            WHERE 1=1
            AND HOURS_TYPE = 'Hours Worked'
            AND REPORTING_PERIOD_BEGIN >= $START_DT --BETWEEN $FROM_DT AND $TO_DT
            GROUP BY ALL)
        WHERE 1=1
        GROUP BY ALL
        ORDER BY HW_MNTH_START_DAY)

 
,  adj_tenure_st AS ( -- THIS IS FROM MITCH'S WORK
    -- NOTE: Specific dates below are the dates that certain roles were created. In order to establish how long a worker has been working in an adjuster role the adj_tenure CTE looks for the earliest date a person held a role with "adjuster" in the title. When the earliest date equals one of these specific dates then the CTE defaults to use the workers hire date, assuming that the individual started their USAA tenure in an adjuster role. 
        SELECT
         CASE WHEN MIN(JOB_POS_EFF_DT) IN ('2016-09-19', '2017-01-22', '2017-02-19', '2017-03-19', '2017-08-06', '2017-10-15', '2017-10-29', '2017-11-12', 
         '2017-12-10', '2017-12-24', '2018-03-18', '2018-06-04', '2019-06-23', '2019-09-29', '2020-06-21', '2020-09-13', '2020-11-22', '2021-07-04', 
         '2022-11-06', '2023-04-30', '2024-06-02', '2024-06-16', '2024-07-28') THEN MIN(HIRE_DT) ELSE MIN(JOB_POS_EFF_DT) END AS ADJ_ST_DT
         ,MIN (HIRE_DT) AS LAST_WORKER_HIRE_DT
         ,WORKER_PARTY_ID
        FROM IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT RPT
        WHERE 1=1
        AND JOB_TITLE_DC LIKE ANY ('%Adjuster%','%Subrogation%','%Examiner%') -- examiner 
        AND COST_CENTER_L4_TXT = 'PNC Consolidated'
        AND COST_CENTER_L8_TXT LIKE '%Claims%'
        GROUP BY WORKER_PARTY_ID
        ORDER BY WORKER_PARTY_ID, ADJ_ST_DT
    )

, calls as ( --- BEGINNING OF CALLS ----
    with inbound as (
            select
                lv.pnc_loss_sk,
                count(distinct INTRACT_UUID_ID) as n_inbound_calls,
                sum(
                     case
                        when INBD_CALL_TRMN_NM = 'NOT ANSWERED' then 1
                        else 0
                    end
                ) as n_inbound_calls_missed,
                count(
                    distinct case
                        when lv.pri_clm_hnd_emp_nr = INBD_WRK_PRTY_ID then INTRACT_UUID_ID
                        else null
                    end
                ) as n_inbound_calls_w_pri_clm_hnd,
                max(INBD_START_TS) as last_inbound_call_ts,
                max(
                    case
                        when lv.pri_clm_hnd_emp_nr = INBD_WRK_PRTY_ID then INBD_START_TS
                        else null
                    end
                ) as last_inbound_call_w_pri_clm_hnd_ts,
                sum(INBD_TALK_TM_SCND_CNT) as total_inbound_talk_time,
                sum(
                    case
                        when lv.pri_clm_hnd_emp_nr = INBD_WRK_PRTY_ID then INBD_TALK_TM_SCND_CNT
                        else 0
                    end
                ) as total_inbound_talk_time_w_pri_clm_hnd
            from
                PPNCCWH.CWH_CLAIMS.CV_LOSS lv
                LEFT JOIN (
                    SELECT PNC_LOSS_SK, MIN(FACT_EFFECTIVE_TS) FCWP_EFFECTIVE_TS
                    FROM PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE
                    WHERE CUR_VER_IND = 'Y' AND XPO_FCWP_QTY = 1
                    GROUP BY ALL
                    ) E ON E.PNC_LOSS_SK = LV.PNC_LOSS_SK AND LV.CUR_VER_IND = 'Y'
                left join IPENTPNCENTERPRISE.CHANNEL_TO_PNC.SV_DAILY_INBD_VOICE_INTRACT_SEG inbd on lv.ni_mbr_nr = inbd.mbr_nr
                    and lv.fnol_dt <= inbd.inbd_start_ts
                    and FCWP_EFFECTIVE_TS >= inbd.inbd_start_ts
            group by
                all
        ),
        outbound as (
            select
                lv.pnc_loss_sk,
                --sc.snapshot_dt,
                count(distinct INTRACT_UUID_ID) as n_outbound_calls,
                count(
                    distinct case
                        when lv.pri_clm_hnd_emp_nr = outbd_WRK_PRTY_ID then INTRACT_UUID_ID
                        else null
                    end
                ) as n_outbound_calls_w_pri_clm_hnd,
                max(OUTBD_START_TS) as last_outbound_call_ts,
                max(
                    case
                        when lv.pri_clm_hnd_emp_nr = outbd_WRK_PRTY_ID then outbd_START_TS
                        else null
                    end
                ) as last_outbound_call_w_pri_clm_hnd_ts,
                sum(OUTBD_TALK_TM_SCND_CNT) as total_outbound_talk_time,
                sum(
                    case
                        when lv.pri_clm_hnd_emp_nr = outbd_WRK_PRTY_ID then outbd_TALK_TM_SCND_CNT
                        else 0
                    end
                ) as total_outbound_talk_time_w_pri_clm_hnd
            from
                PPNCCWH.CWH_CLAIMS.CV_LOSS lv
                LEFT JOIN (
                    SELECT PNC_LOSS_SK, MIN(FACT_EFFECTIVE_TS) FCWP_EFFECTIVE_TS
                    FROM PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE
                    WHERE CUR_VER_IND = 'Y' AND XPO_FCWP_QTY = 1
                    GROUP BY ALL
                    ) E ON E.PNC_LOSS_SK = LV.PNC_LOSS_SK AND LV.CUR_VER_IND = 'Y'
                left join IPENTPNCENTERPRISE.CHANNEL_TO_PNC.SV_DAILY_OUTBD_VOICE_INTRACT_SEG outb on lv.ni_mbr_nr = outb.mbr_nr
                and lv.fnol_dt <= outb.outbd_START_TS
                and FCWP_EFFECTIVE_TS >= outb.outbd_START_TS
            group by
                all
        )
    select
        inbound.*,
        outbound.* exclude (pnc_loss_sk)
    from
        inbound
        inner join outbound on inbound.pnc_loss_sk = outbound.pnc_loss_sk

) --- END OF CALLS -----

, comms as ( --- BEGINNING OF CCOMMS AND EMAILS ----
    
        with communication as (
            -- Outbound communications
            select
                sc.PNC_LOSS_SK,
                a.COM_UID_TXT,
                TO_TIMESTAMP(a.EVT_TS_NR) EVT_TS_NR,
                a.EVT_CHNL_TXT,
                a.ACTOR_ID,
                HEX_DECODE_STRING(
                    PROTEGRITY.PTY.UNPROTECT_TEXTENCRYPT(
                        TO_CHAR(
                            TRY_BASE64_DECODE_BINARY(TRIM(a.EVT_BODY_TXT)),
                            'HEX'
                        )
                    )
                ) as DECRYPT_BODY,
                'Outbound' as DIRECTION
            from PPNCCWH.CWH_CLAIMS.CV_LOSS sc
            INNER JOIN MSAT ON MSAT.MSAT_PNC_LOSS_SK = SC.PNC_LOSS_SK 
            inner join ppnccwh.cwh_keys.sk_pnc_loss b on sc.pnc_loss_sk = b.pnc_loss_sk
            inner join PPNCSRC.CLM_DGTL.EVT_CONHUB_COMM_OUTBD_ACTV a on b.loss_enty_uid = a.claim_uid_txt
            where
                a.EVT_CHNL_TXT IN ('CCOM', 'EMAIL')
                and a.EVT_BODY_TXT is not null
                and length(
                    REGEXP_REPLACE(TRIM(a.EVT_BODY_TXT), '[\r\n\t ]', '')
                ) > 0
                --and TO_TIMESTAMP(a.EVT_TS_NR) <= sc.snapshot_dt 
                AND SC.CUR_VER_IND = 'Y'
            qualify row_number() over (
                partition by sc.pnc_loss_sk,
                a.com_uid_txt
                order by
                    EVT_TS_NR
            ) = 1
            
            union all
            
            -- Inbound communications
            select
                sc.PNC_LOSS_SK,
                a.COM_UID_TXT,
                TO_TIMESTAMP(a.RCV_EVT_RECEIVEDON_TS_NR) EVT_TS_NR,
                a.RCV_EVT_CHNL_TXT as EVT_CHNL_TXT,
                'Member' as ACTOR_ID,
                HEX_DECODE_STRING(
                    PROTEGRITY.PTY.UNPROTECT_TEXTENCRYPT(
                        TO_CHAR(
                            TRY_BASE64_DECODE_BINARY(TRIM(a.RCV_EVT_BODY_TXT)),
                            'HEX'
                        )
                    )
                ) as DECRYPT_BODY,
                'Inbound' as DIRECTION
            from PPNCCWH.CWH_CLAIMS.CV_LOSS sc
            INNER JOIN MSAT ON MSAT.MSAT_PNC_LOSS_SK = SC.PNC_LOSS_SK 
            inner join ppnccwh.cwh_keys.sk_pnc_loss b on sc.pnc_loss_sk = b.pnc_loss_sk
            inner join PPNCSRC.CLM_DGTL.EVT_CONHUB_COMM_INBD_ACTV a on b.loss_enty_uid = a.claim_uid_txt
            where
                a.RCV_EVT_CHNL_TXT IN ('CCOM', 'EMAIL')
                and a.RCV_EVT_BODY_TXT is not null
                and length(
                    REGEXP_REPLACE(TRIM(a.RCV_EVT_BODY_TXT), '[\r\n\t ]', '')
                ) > 0
                --and TO_TIMESTAMP(a.RCV_EVT_RECEIVEDON_TS_NR) <= sc.snapshot_dt
                AND SC.CUR_VER_IND = 'Y'
            qualify row_number() over (
                partition by sc.pnc_loss_sk, 
                a.com_uid_txt
                order by
                    EVT_TS_NR
            ) = 1
        ),
        
        previous as (
            select
                PNC_LOSS_SK,
                DIRECTION,
                EVT_TS_NR,
                DECRYPT_BODY,
                LAG(DIRECTION) OVER (PARTITION BY PNC_LOSS_SK ORDER BY EVT_TS_NR) as PREV_DIRECTION,
                CASE 
                    WHEN DIRECTION = 'Inbound' AND LAG(DIRECTION) OVER (PARTITION BY PNC_LOSS_SK ORDER BY EVT_TS_NR) = 'Inbound'
                    THEN DATEDIFF('HOUR', LAG(EVT_TS_NR) OVER (PARTITION BY PNC_LOSS_SK ORDER BY EVT_TS_NR), EVT_TS_NR)
                    ELSE NULL
                END as HOURS_SINCE_PREV_MSG,
                row_number() over (partition by PNC_LOSS_SK order by EVT_TS_NR desc) as msg_rank,
                case when DIRECTION = 'Inbound' then
                    case
                        when length(DECRYPT_BODY) < 30 and lower(DECRYPT_BODY) rlike '.*(thank|thx|ok|\\bk\\b|sounds good|got it|received).*' then 0
                        when contains(DECRYPT_BODY, '?') then 1
                        when lower(DECRYPT_BODY) rlike '.*(what|when|where|why|how|who|can you|will there|is there|are there|next step).*' then 1
                        when length(DECRYPT_BODY) < 20 then 0
                        else 1
                    end
                else 0 end as RESPONSE_IND
            from communication
        ),
        
        previous_agg as (
                select
                    PNC_LOSS_SK,
                    sum(RESPONSE_IND) as TOTAL_INBOUND_REQUIRING_RESPONSE,
                    max(case when msg_rank = 1 and DIRECTION = 'Inbound' and RESPONSE_IND = 1 then 1 else 0 end) as UNANSWERED_INBOUND_FLAG
                from previous
                group by ALL --1, 2
        ),
            
        all_counts as (
            select 
                PNC_LOSS_SK,
                -- Outbound count
                COUNT(CASE WHEN DIRECTION = 'Outbound' AND EVT_CHNL_TXT = 'CCOM' THEN COM_UID_TXT END) AS CCOM_OUT_COUNT,
                COUNT(CASE WHEN DIRECTION = 'Outbound' AND EVT_CHNL_TXT = 'EMAIL' THEN COM_UID_TXT END) AS EMAIL_OUT_COUNT,
                MAX(CASE WHEN DIRECTION = 'Outbound' AND EVT_CHNL_TXT = 'CCOM' THEN EVT_TS_NR END) AS LATEST_CCOM_OUT_TS,
                MAX(CASE WHEN DIRECTION = 'Outbound' AND EVT_CHNL_TXT = 'EMAIL' THEN EVT_TS_NR END) AS LATEST_EMAIL_OUT_TS,
                -- Inbound count
                COUNT(CASE WHEN DIRECTION = 'Inbound' AND EVT_CHNL_TXT = 'CCOM' THEN COM_UID_TXT END) AS CCOM_IN_COUNT,
                COUNT(CASE WHEN DIRECTION = 'Inbound' AND EVT_CHNL_TXT = 'EMAIL' THEN COM_UID_TXT END) AS EMAIL_IN_COUNT,
                MAX(CASE WHEN DIRECTION = 'Inbound' AND EVT_CHNL_TXT = 'CCOM' THEN EVT_TS_NR END) AS LATEST_CCOM_IN_TS,
                MAX(CASE WHEN DIRECTION = 'Inbound' AND EVT_CHNL_TXT = 'EMAIL' THEN EVT_TS_NR END) AS LATEST_EMAIL_IN_TS
            from communication
            group by PNC_LOSS_SK
        )
        
        select 
            c.*,
            p.PREV_DIRECTION,
            p.HOURS_SINCE_PREV_MSG,
            pa.TOTAL_INBOUND_REQUIRING_RESPONSE,
            pa.UNANSWERED_INBOUND_FLAG,
            ac.CCOM_OUT_COUNT,
            ac.EMAIL_OUT_COUNT,
            ac.LATEST_CCOM_OUT_TS,
            ac.LATEST_EMAIL_OUT_TS,
            ac.CCOM_IN_COUNT,
            ac.EMAIL_IN_COUNT,
            ac.LATEST_CCOM_IN_TS,
            ac.LATEST_EMAIL_IN_TS,
        from communication c
        left join previous p on c.PNC_LOSS_SK = p.PNC_LOSS_SK 
        left join previous_agg pa on c.PNC_LOSS_SK = pa.PNC_LOSS_SK 
        left join all_counts ac on c.PNC_LOSS_SK = ac.PNC_LOSS_SK 
        qualify row_number() over (partition by c.PNC_LOSS_SK order by p.EVT_TS_NR desc nulls last) = 1
    
    ) ----END OF CCOM AND EMAILS ---

, ANSWER_RATE AS ( ------ START OF ANSWER RATE ------
    SELECT * FROM ( 
            with EXTENSIONBREAKS AS ( -- ADDED NEW EXTENSION LOGIC FROM NICOLE TO IMPLEMENT WHEN EXTENSIONS ARE REASSIGNED
                            SELECT *,        
                            CASE WHEN WORKER_PARTY_ID <> NEXT_WORKER_PARTY_ID THEN 1 ELSE 0 END AS IS_BREAK, --- identifies change in worker_party_id to extension
                                CASE WHEN VALID_TO_DT_PRE IS NULL THEN '2999-12-31' 
                                        WHEN  WRL_ACTIVE = 'N' THEN MAX(VALID_TO_DT_PRE) ---- NEW CONDITION TO REMOVED NON-ACTIVE EMPLOYEES
                                        WHEN WR_VALID_TO > VALID_TO_DT_PRE THEN WR_VALID_TO
                                            ELSE VALID_TO_DT_PRE 
                                                END AS VALID_TO_DT
                            
                        -- --------------- SUBQUERY TO PULL EXTENSIONS TO CREATE FULL VALID FROM AND VALID TO VARIABLES ----------    
                        FROM (
                                SELECT
                                EXTENSION,
                                WORKER_PARTY_ID,
                                WR_VALID_FROM,
                                WR_VALID_TO,     
                                WR_ACTIVE,
                                WRL_ACTIVE,
                                
                                WR_R8,
                                RESOURCE_LEVEL_08_TXT,        
                                LEAD(WORKER_PARTY_ID,1) OVER (PARTITION BY EXTENSION ORDER BY VALID_FROM_DT) AS NEXT_WORKER_PARTY_ID,
                                VALID_FROM_DT, --- inbound call date
                                LEAD(VALID_FROM_DT,1) OVER (PARTITION BY EXTENSION ORDER BY VALID_FROM_DT) AS VALID_TO_DT_PRE ---- PRE VALID TO CALC - NEXT VALID FROM DT

                            FROM ( 
                                    SELECT DISTINCT
                                    I.INBD_DNIS_NR AS EXTENSION, -- 7 digit extension (2 digit cluster + 5 digit ext)
                                    I.INBD_WRK_PRTY_ID AS WORKER_PARTY_ID,
                                    I.INBD_TRANS_DT AS VALID_FROM_DT, ---- INBOUND CALL DATE
                                        
                                    DATE(WRL.VALID_FROM_TS) AS WR_VALID_FROM, ---- NEXT VALID FROM AFTER CALL
                                    DATE(WRL.VALID_TO_TS) AS WR_VALID_TO, ----- NEXT VALID FROM AFTER CALL

                                    WR.COST_CENTER_L8_TXT AS RESOURCE_LEVEL_08_TXT,
                                    WRL.COST_CENTER_L8_TXT AS WR_R8, ---- NEXT COST CENTER L8

                                    WR.ACTIVE_IND AS WR_ACTIVE,
                                    WRL.ACTIVE_IND AS WRL_ACTIVE,

                                FROM IPENTPNCENTERPRISE.CHANNEL_TO_PNC.SV_DAILY_INBD_VOICE_INTRACT_SEG I

                                INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR ON I.INBD_WRK_PRTY_ID = WR.WORKER_PARTY_ID
                                AND I.INBD_START_TS >= WR.VALID_FROM_TS AND I.INBD_START_TS < WR.VALID_TO_TS

                                INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WRL ON I.INBD_WRK_PRTY_ID = WRL.WORKER_PARTY_ID
                                AND WRL.VALID_FROM_TS > I.INBD_START_TS
                                    
                                WHERE I.INBD_TRANS_DT >= DATEADD(MONTH, -6, $START_DT) --- to build extensions
                                
                                ORDER BY I.INBD_TRANS_DT
                                )
                            )

                            WHERE VALID_TO_DT_PRE <= WR_VALID_TO
                            GROUP BY ALL
                            QUALIFY ROW_NUMBER () OVER (PARTITION BY EXTENSION, WORKER_PARTY_ID, VALID_FROM_DT ORDER BY VALID_TO_DT DESC) = 1 --- ensures 1 row per extension and valid 
                        )
                            --------- ASSIGN A NUMBER FOR EACH PERIOD/CHANGE OF EXTENSION THAT OCCURS ----------
                        , GROUPPERIODS AS (
                            SELECT
                                EXTENSION
                                , WORKER_PARTY_ID
                                , RESOURCE_LEVEL_08_TXT        
                                , VALID_FROM_DT
                                , VALID_TO_DT
                                , IS_BREAK
                                , SUM(IS_BREAK) OVER (PARTITION BY EXTENSION ORDER BY VALID_FROM_DT) AS PERIOD_GROUP  ---- Assign a group identifier for continuous periods
                                , IFF(IS_BREAK=1,VALID_FROM_DT+1,VALID_TO_DT) AS NEW_VALID_TO     
                                , LAG(WORKER_PARTY_ID) OVER (PARTITION BY EXTENSION ORDER BY VALID_FROM_DT) AS PREV_WORKER_PARTY_ID

                            FROM EXTENSIONBREAKS
                        )

                        , NEW_GRP_PERIODS AS (
                            SELECT *,
                                    CASE WHEN PREV_WORKER_PARTY_ID IS NOT NULL AND PREV_WORKER_PARTY_ID <> WORKER_PARTY_ID THEN LAG(NEW_VALID_TO,1) OVER (PARTITION BY EXTENSION ORDER BY VALID_FROM_DT) ELSE VALID_FROM_DT END AS ADJUSTED_VALID_FROM_DT
                            FROM GROUPPERIODS
                        )
                        ---- COLLAPSE GROUPS INTO PERIODS - 1 ADJUSTER, 1 EXTENSION, 1 VALID FROM DT, 1 VALID TO DT collapse groups into periods
                        , EXTENSIONS AS (
                            SELECT
                                extension
                                , worker_party_id
                                , resource_level_08_txt
                                , MIN(VALID_FROM_DT) AS VALID_FROM_DT
                                -- , MIN(ADJUSTED_VALID_FROM_DT) AS CONTINUOUS_VALID_FROM_DT ---- NOT NEEDED SINCE A GAP BETWEEN ASSIGNMENTS OCCURS
                                , MAX(COALESCE(NEW_VALID_TO, VALID_FROM_DT))-1 AS VALID_TO_DT --ADJUSTED_VALID_TO_DT
                                
                            FROM NEW_GRP_PERIODS gp
                            WHERE RESOURCE_LEVEL_08_TXT = 'Claims General Manager'
                            GROUP BY ALL
                        )


                        , IVR_CALLS_W_EXT AS 
                        (
                            SELECT
                                IVR.INBD_TRANS_DT,
                                E.WORKER_PARTY_ID,
                                CONCAT(LEFT(IVR.INBD_PRPH_VRBL_10_VALUE_TXT, 2), SUBSTRING(IVR.INBD_PRPH_VRBL_10_VALUE_TXT, 4, 5)) AS VM_EXTENSION,
                                'IVR TRANSFER TO VM' AS CALLTYPE

                            FROM IPENTPNCENTERPRISE.CHANNEL_TO_PNC.SV_DAILY_INBD_VOICE_INTRACT_SEG IVR
                            INNER JOIN EXTENSIONS E ON VM_EXTENSION = E.EXTENSION AND IVR.INBD_TRANS_DT BETWEEN E.VALID_FROM_DT AND E.VALID_TO_DT

                            WHERE   IVR.ROUTE_TO_VM_IND = 1
                                AND IVR.PREV_SEG_CALL_DSPN_NM = 'IVR'
                                --AND HOUR(IVR.INBD_START_TS) BETWEEN 6 AND 18
                                AND IVR.INBD_TRANS_DT >= $START_DT
                            AND IVR.INBD_TRANS_DT <= CURRENT_DATE
                        )

                        , TRANSFERS_W_EXT AS 
                        (
                            SELECT
                                T.SEND_ICM_TRANSACTION_DT,
                                E.WORKER_PARTY_ID,
                                CONCAT(LEFT(T.TRANSFER_TARGET_TXT, 2), SUBSTRING(T.TRANSFER_TARGET_TXT, 4, 5)) AS TRANSFER_EXTENSION,
                                'REP TRANSFER TO VM' AS CALLTYPE

                            FROM IPENTPNCENTERPRISE.CHANNEL_TO_PNC.SV_M_NCH_FC_ENT_CALL_TRANSFERS T
                            INNER JOIN EXTENSIONS E ON TRANSFER_EXTENSION = E.EXTENSION AND T.SEND_ICM_TRANSACTION_DT BETWEEN E.VALID_FROM_DT AND E.VALID_TO_DT

                            WHERE
                                    T.TRANSFER_TYPE_DC = 'Internal to Voicemail'
                                    --AND HOUR(T.SEND_ICM_TRANSACTION_TS) BETWEEN 6 AND 18
                                    AND T.SEND_ICM_TRANSACTION_DT >= $START_DT
                            AND T.SEND_ICM_TRANSACTION_DT <= CURRENT_DATE
                        )

                        , IBC_ANSWERED AS 
                        (
                            SELECT
                                I.INBD_TRANS_DT,
                                I.INBD_WRK_PRTY_ID,
                                CASE WHEN I.CALL_ANSR_IND = 1 THEN 'ANSWERED' 
                                    WHEN I.ABAND_IN_QUEUE_CALL_IND = 1 OR I.ABAND_NOT_QUEUE_CALL_IND = 1 OR I.ABAND_AT_AGENT_IND = 1 
                                    THEN 'HANGUP'
                                    -- WHEN I.FAIL_SW_IND = 1 OR I.DISCON_BY_ROUTE_IND = 1 OR I.ABAND_NTWK_IND = 1 THEN 'HANGUP'
                                END AS CALLTYPE

                            FROM IPENTPNCENTERPRISE.CHANNEL_TO_PNC.SV_DAILY_INBD_VOICE_INTRACT_SEG I
                            INNER JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WR ON I.INBD_WRK_PRTY_ID = WR.WORKER_PARTY_ID
                                        AND I.INBD_TRANS_DT >= DATE(WR.VALID_FROM_TS) AND I.INBD_TRANS_DT < DATE(WR.VALID_TO_TS)
                                        AND WR.COST_CENTER_L8_TXT ='Claims General Manager' -- filter added to pull in only Claims extensions

                            WHERE  1=1--HOUR(I.INBD_START_TS) BETWEEN 6 AND 18
                                AND INBD_TRANS_DT >= $START_DT
                            AND INBD_TRANS_DT <= CURRENT_DATE
                                AND I.ROUTE_TO_VM_IND = 0
                                AND CALLTYPE IS NOT NULL
                        )

                        , COMB_CALLS AS 
                        (
                            SELECT
                                INBD_TRANS_DT,
                                WORKER_PARTY_ID,
                                CALLTYPE
                            FROM IVR_CALLS_W_EXT
                            UNION ALL
                            SELECT
                                SEND_ICM_TRANSACTION_DT AS INBD_TRANS_DT,
                                WORKER_PARTY_ID,
                                CALLTYPE
                            FROM TRANSFERS_W_EXT
                            UNION ALL
                            SELECT
                                INBD_TRANS_DT,
                                INBD_WRK_PRTY_ID AS WORKER_PARTY_ID,
                                CALLTYPE
                            FROM IBC_ANSWERED
                        )

                        , COMB_CALLS_AGG AS 
                        (
                            SELECT 
                                C.INBD_TRANS_DT, -- AS_OF_DT,
                                C.WORKER_PARTY_ID,
                                SUM(CASE WHEN C.CALLTYPE = 'ANSWERED' THEN 1 ELSE 0 END) AS ANSWERED,
                                COUNT(*) AS CALLS,
                            FROM COMB_CALLS C
                            INNER JOIN PPNCCWH.CWH_SHARED.DM_DATE D ON C.INBD_TRANS_DT = D.CALENDAR_DT
                            -- WHERE D.USAA_OBSRV_HOL_IND = 'N'
                            --     AND D.DAY_OF_WEEK_NR NOT IN (1,7)
                            GROUP BY ALL
                        )
                    SELECT * FROM COMB_CALLS_AGG
                )
            ) --------- END OF ANSWER RATE ------------

----Adherence----
, ADHERENCE AS (
    SELECT
        ADHER_DT AS AS_OF_DT
        , WRK_PRTY_ID AS WORKER_PARTY_ID
        --- FOR ADHERENCE ---
        , SUM(OPEN_IN_ADHER_SCND_CNT) AS TIME_IN_ADHERENCE_QTY
        , SUM(OPEN_SCHED_SCND_CNT) AS SCHEDULE_TIME_QTY
        --- FOR CONFORMANCE ---
        , SUM(OPEN_ACTL_MNG_RND_CNT) AS OPEN_TIME_QTY -- total actual open time
        -- CONFORMANCE = actual open time divided by scheduled open time
    FROM IPENTPNCENTERPRISE.CHANNEL_TO_PNC.SV_DLY_AGENT_SCHED_ADHER ADH
    -- INNER JOIN IPENTPNCENTERPRISE.CHANNEL_TO_PNC.SV_W_CCR_CS_MU_MAPPING MM ON MM.MU_NR = ADH.MNG_UNIT_NR
    WHERE 1=1 
        -- and ADH.ADHER_DT >= MM.ACTIVATE_TS 
        -- AND ADH.ADHER_DT <= COALESCE(MM.DEACTIVATE_TS, '9999-12-31') 
        AND YEAR(ADH.ADHER_DT) >= year($START_DT)
    GROUP BY ALL
) --- END OF ADHERENCE ----

, OPEN_TO_FIRST_PAYMENT AS ( -- ALIGNED TO METHOD OF CALCULATION IN PROPERTY SCORECARD DASHBOARD
            SELECT
                CYCLE_TIME_GOAL,
                CYCLE_TIME_HOURS,
                CYCLE_TIME_DAYS,
                PAYMENT_LESS_THAN_7_DAYS_QTY, --CYCLE_TIME_SUCCESS
                'OPEN TO PAY' AS METRIC,
                TO_DATE(END_TOLLGATE_DT) AS AS_OF_DT,
                PRI_CLM_HND_EMP_NR, -- AS EMP_NR,
                PNC_LOSS_SK,
                LOSS_VER_SK       
                FROM
                (
                    WITH LOSS_EXPOSURE AS
                        (
                        SELECT  * 
                        FROM    PPNCCWH.CWH_CLAIMS.CV_LOSS_EXPOSURE
                        WHERE   XPO_ORIGL_OPEN_DT <> '1800-01-01'
                        )
                    , SIMPLE_CONTENTS AS
                    (
                        SELECT
                            L.PNC_LOSS_SK
                        FROM    PPNCCWH.CWH_CLAIMS.CV_LOSS L

                        WHERE   L.CUR_VER_IND = 'Y'
                            AND YEAR(L.FACT_EFFECTIVE_DT) >= 2024 -- WE DON'T START TRACKING ON PROP EX UNTIL JUNE 2024
                            AND L.LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
                            AND L.PNC_LINE_OF_BUS_CD IN ('HOM','FIR','VPP','REN')
                            AND L.LOSS_CAU_SUBTYP_DC <> 'MOVING AND STORAGE'
                            AND L.SIU_ASGMT_IND = 'N'
                            -- MAKE SURE ITS BETWEEN .01 AND 5K --
                            AND L.PNC_LOSS_SK IN (SELECT PNC_LOSS_SK
                                                FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION
                                                GROUP BY PNC_LOSS_SK
                                                HAVING SUM(ALLOC_STD_INDM_AMT) BETWEEN .01 AND 5000)
                            -- MAKES SURE ITS CONTENTS ONLY --
                            AND L.PNC_LOSS_SK IN (SELECT
                                                        PNC_LOSS_SK
                                                    FROM LOSS_EXPOSURE
                                                    WHERE CUR_VER_IND = 'Y'
                                                    AND XPO_HNDL_STAT_DC <> 'IDENTIFIED IN ERROR'
                                                    GROUP BY PNC_LOSS_SK
                                                    HAVING SUM(CASE WHEN CLM_GRP_LEV_4_DC IN ('UPP','VPP') THEN 1 ELSE 0 END) = COUNT(LOSS_EXPOSURE_SK))
                            -- MAKE SURE IT IS NOT REFERRED TO SIU --
                            AND L.PNC_LOSS_SK NOT IN (SELECT DISTINCT PNC_LOSS_SK
                                                        FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_SIU_RFRL)
                            -- MAKE SURE NO CRS INVOLVED --
                            AND L.PNC_LOSS_SK NOT IN (SELECT DISTINCT SR.PNC_LOSS_SK
                                                        FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_SVC_RQST SR
                                                        WHERE SR.CURR_VER_IND = 'Y'
                                                            AND SR.SVC_RQST_CTGY_NM = 'CLAIMS REPLACEMENT SERVICES'
                                                            AND SR.SVC_RQST_STAT_NM NOT IN ('DRAFT','CANCELED'))
                    )
                    , OTP_BEGIN AS  -- BEGIN TOLLGATE (FIRST EXPOSURE OPEN)
                    (
                        SELECT
                                E.PNC_LOSS_SK,
                                MIN(E.FACT_EFFECTIVE_TS) AS BEGIN_TOLLGATE_TS,
                                TO_DATE(BEGIN_TOLLGATE_TS) AS BEGIN_TOLLGATE_DT

                        FROM        LOSS_EXPOSURE E
                        INNER JOIN ( -- MAKE SURE ALL EXPOSURES ARE NOT ALL EQUAL TO IDENTIFIED IN ERROR OR VOID
                                    SELECT
                                            E.PNC_LOSS_SK,
                                            SUM(CASE WHEN E.XPO_HNDL_STAT_DC IN ('IDENTIFIED IN ERROR','VOID') THEN 1 ELSE 0 END) AS IDERRVOID,
                                            COUNT(E.LOSS_EXPOSURE_SK) AS EXPOSURES
                                    FROM LOSS_EXPOSURE E
                                    WHERE E.CUR_VER_IND = 'Y'
                                    GROUP BY ALL
                                    HAVING IDERRVOID <> EXPOSURES
                                    ) VAL_EXPOS ON E.PNC_LOSS_SK = VAL_EXPOS.PNC_LOSS_SK
                        INNER JOIN  PPNCCWH.CWH_CLAIMS.CV_LOSS L ON E.PNC_LOSS_SK = L.PNC_LOSS_SK
                        LEFT JOIN   SIMPLE_CONTENTS SC ON L.PNC_LOSS_SK = SC.PNC_LOSS_SK  -- USED TO REMOVE SIMPLE CONTENTS

                        WHERE       L.CUR_VER_IND = 'Y'
                                    AND YEAR(L.FACT_EFFECTIVE_DT) >= 2024 -- WE DON'T START TRACKING ON PROP EX UNTIL JUNE 2024
                                    AND L.PNC_LINE_OF_BUS_CD NOT IN ('AUT') -- FILTER SCOPE
                                    AND L.LOSS_RPT_STAT_DC = 'LOSS'
                                    AND L.LOSS_STATUS_DC <> 'DELETE'
                                    AND E.XPO_ORIGL_OPEN_QTY > 0
                                    AND SC.PNC_LOSS_SK IS NULL
                        GROUP BY ALL
                        --HAVING BEGIN_TOLLGATE_DT >= DATEADD('MONTHS',-13,LAST_DAY(CURRENT_DATE-2)) + 1
                    )

                , OTP_CUTOFF AS -- DEFINE CYCLE TIME GOAL, GET PCH CREDITED IF GOAL NOT MET
                (
                    SELECT      LV.PNC_LOSS_SK, -- VERSION OF LOSS INFO, PRIOR TO CLOCK STOP
                                LV.LOSS_VER_SK,
                                B.* EXCLUDE (PNC_LOSS_SK), -- BEGIN TOLLGATE (FIRST EXPOSURE OPEN)
                                DATEADD('DAYS',7,B.BEGIN_TOLLGATE_DT) AS END_TOLLGATE_GOAL_TS, -- WHEN THE CLOCK STOPS
                                TO_DATE(END_TOLLGATE_GOAL_TS) AS END_TOLLGATE_GOAL_DT,
                                -- 7 DAY GOAL REQUESTED IN TTP -- THIS DIFFERS FROM PROP SCORECARD
                                LV.PRI_CLM_HND_EMP_NR AS CUTOFF_PCH_EMP_NR -- PCH AT CUTOFF (DID NOT MEET GOAL)

                    FROM        OTP_BEGIN AS B
                    INNER JOIN  PPNCCWH.CWH_CLAIMS.CV_LOSS AS LV USING (PNC_LOSS_SK)

                    WHERE       LV.FACT_EFFECTIVE_DT <= DATEADD('DAYS',7,B.BEGIN_TOLLGATE_DT) -- DATA PRIOR TO GOAL

                    QUALIFY     ROW_NUMBER() OVER (
                                    PARTITION BY LV.PNC_LOSS_SK
                                    ORDER BY
                                        LV.FACT_EFFECTIVE_TS DESC) = 1 -- LAST VER OF LOSS W/CONTACT <= CUTOFF
                )

                , OTP_END AS   -- MADE FIRST INDEMNITY PAYMENT
                (
                    SELECT
                            A.PNC_LOSS_SK,
                            A.FACT_EFFECTIVE_TS AS END_TOLLGATE_OTP_TS, -- FIRST PAYMENT, SEE QUALIFY STATEMENT
                            TO_DATE(END_TOLLGATE_OTP_TS) AS END_TOLLGATE_OTP_DT,
                            L.PRI_CLM_HND_EMP_NR AS OTP_PCH_EMP_NR -- PCH AT FAXC (MET GOAL)

                    FROM        OTP_BEGIN
                    INNER JOIN  PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION A USING (PNC_LOSS_SK)
                    INNER JOIN  PPNCCWH.CWH_CLAIMS.CV_LOSS_DISBURSEMENT D ON A.LOSS_DISBURSEMENT_SK = D.LOSS_DISBURSEMENT_SK
                                AND D.CUR_VER_IND = 'Y'
                                AND D.DISB_STAT_DC <> ' REJECTED'
                    INNER JOIN  PPNCCWH.CWH_CLAIMS.CV_LOSS L ON L.PNC_LOSS_SK = A.PNC_LOSS_SK
                                AND L.LOSS_VER_SK = A.LOSS_VER_SK

                    WHERE A.ALLOC_STD_INDM_AMT > 0

                    QUALIFY ROW_NUMBER () OVER (PARTITION BY A.PNC_LOSS_SK ORDER BY A.FACT_EFFECTIVE_TS ASC) = 1
                )

                , OTP_GOAL AS   -- DETERMINE END TOLLGATE, AND WHETHER GOAL WAS MET
                (
                    SELECT
                                C.PNC_LOSS_SK,
                                C.LOSS_VER_SK,
                                -- CALCULATE GOAL ACHIEVEMENT
                                C.BEGIN_TOLLGATE_DT AS_OF_DT,
                                DATEDIFF('DAYS',C.BEGIN_TOLLGATE_DT, C.END_TOLLGATE_GOAL_DT) AS CYCLE_TIME_GOAL,
                                NULL  AS CYCLE_TIME_HOURS, -- DOES NOT APPLY TO OTP
                                DATEDIFF('HOURS',C.BEGIN_TOLLGATE_DT, A.END_TOLLGATE_OTP_DT) AS CYCLE_TIME_DAYS,
                                IFF(CYCLE_TIME_DAYS<=CYCLE_TIME_GOAL,1,0) AS PAYMENT_LESS_THAN_7_DAYS_QTY , --AS CYCLE_TIME_SUCCESS,

                                -- USE ACTIVITY PCH IF MADE GOAL, OTHERWISE USE LAST PCH ASSIGNED < CLOCK STOP
                                IFF(PAYMENT_LESS_THAN_7_DAYS_QTY = 1, A.OTP_PCH_EMP_NR,       C.CUTOFF_PCH_EMP_NR)    AS PRI_CLM_HND_EMP_NR, -- OWNER CREDITED
                                IFF(PAYMENT_LESS_THAN_7_DAYS_QTY = 1, A.END_TOLLGATE_OTP_DT,  A.END_TOLLGATE_OTP_DT) AS END_TOLLGATE_TS,    -- END TOLLGATE

                                TO_DATE(END_TOLLGATE_TS) AS END_TOLLGATE_DT

                    FROM        OTP_CUTOFF AS C
                    INNER JOIN   OTP_END    AS A ON A.PNC_LOSS_SK = C.PNC_LOSS_SK
                )

                SELECT * 
                FROM OTP_GOAL 
                )
) -- END OF PROPERTY OPEN TO FIRST PAY ---

, ORIGINAL_CLAIM_CLOSE AS ( -- CYCLE TIME ---
      SELECT
          LOSS.PNC_LOSS_SK
          , LOSS.LOSS_ORIGL_OPEN_TS 
          , LOSS.LOSS_ORIGL_CLOSE_TS 
          , LOSS.PRI_CLM_HND_EMP_NR AS WORKER_PARTY_ID
          , IFF(USER_GROUP.GRP_NM IS NULL, LOSS.PRI_CLM_HND_UNIT_MST_NM, USER_GROUP.GRP_NM) AS MST_GROUP_NAME
      FROM PPNCCWH.CWH_CLAIMS.CV_LOSS LOSS 
          LEFT JOIN (select GRP_NM,USR_GRP_SK,FACT_EFFECTIVE_TS,FACT_EFFECTIVE_END_TS from PPNCCWH.CWH_CLAIMS.CV_CLAIM_USER_GROUP) USER_GROUP ON LOSS.PRI_CLM_HND_USR_GRP_SK = USER_GROUP.USR_GRP_SK AND LOSS.FACT_EFFECTIVE_TS BETWEEN USER_GROUP.FACT_EFFECTIVE_TS AND USER_GROUP.FACT_EFFECTIVE_END_TS       
      WHERE LOSS.LOSS_ORIGL_CLOSE_QTY = 1 AND year(LOSS_ORIGL_CLOSE_TS) >= YEAR($START_DT)
  ),

  LOSS_DETAIL
AS (
	SELECT LOS.PNC_LOSS_SK
        ,LOS.LOSS_VER_SK
		,LOS.NI_MBR_NR || '-' || LOS.LOSS_RPT_SEQ_NR AS CLAIM_NUMBER
		,LOS.FNOL_TS
        ,LOS.FACT_EFFECTIVE_TS AS AS_OF_DT
		,LOS.CAT_IND
        ,LOS.REC_SYS_ORIG_CD
        ,LOS.LOSS_SYS_ORIG_CD
        ,LOS.CNTC_METH_DC
		,LOS.LOSS_CAU_DC
		,LOS.LOSS_LOC_CD
        ,LOS.PRI_CLM_HND_UNIT_NR
		,CASE WHEN LOS.REC_SYS_ORIG_CD = 'CLAIMS-PERS-GWCC' AND LOS.LOSS_SYS_ORIG_CD = 'CLAIMS-PERS-CLR' THEN 'Y' ELSE 'N' END AS MIGRATION_IND
		,LOS.LOSS_STATUS_DC
		,aa_worker_report.INDIV_FULL_NM AS PCH_OWNER_NAME
  		,aa_worker_report.MANAGER_LEVEL_NM AS PCH_OWNER_MANAGER
  		,aa_worker_report.DIRECTOR_LEVEL_NM AS PCH_OWNER_DIRECTOR
  		,aa_worker_report.EXEC_DIRECTOR_LEVEL_NM AS PCH_OWNER_ED
  		,aa_worker_report.AVP_LEVEL_NM AS PCH_OWNER_AVP
		,IFF(USER_GROUP.GRP_NM IS NULL, LOS.PRI_CLM_HND_UNIT_MST_NM, USER_GROUP.GRP_NM) AS PCH_MST_GROUP_NAME
    ,CASE 
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('PNC Claims Litigation','Claims Litigation','Enterprise Litigation','Claims Litigation Operations') THEN 'Litigation'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Subrogation') THEN 'Subrogation'
        WHEN UPPER(AA_WORKER_REPORT.COST_CENTER_L11_TXT) in ( 'INSIDE OPERATIONS' , 'GLASS AND ROADSIDE') AND UPPER(AA_WORKER_REPORT.COST_CENTER_NM) LIKE ('%GLASS AND ROADSIDE%') THEN 'Glass and Roadside'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Auto Injury') AND UPPER(AA_WORKER_REPORT.COST_CENTER_L12_TXT) ILIKE ANY ('%3P%', '%3RD%') THEN 'Third Party Injury'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Auto Injury') AND UPPER(AA_WORKER_REPORT.COST_CENTER_L12_TXT) ILIKE ANY ('%1P%', '%1ST%') THEN 'First Party Injury'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Auto Injury') THEN 'Third Party Injury'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Auto Non Injury', 'Auto Claims Catastrophe','Claims Auto Express','Claims Auto Core','Claims Auto Complex') THEN 'Auto Non Injury'
        WHEN UPPER(AA_WORKER_REPORT.COST_CENTER_L11_TXT) LIKE 'ATF' THEN 'ATF'
        WHEN AA_WORKER_REPORT.INDIV_FULL_NM = '-' AND UPPER(PCH_MST_GROUP_NAME) LIKE ('%GLASS%') THEN 'Glass and Roadside'
        WHEN AA_WORKER_REPORT.INDIV_FULL_NM = '-' AND UPPER(PCH_MST_GROUP_NAME) LIKE ('%ROADSD%') THEN 'Glass and Roadside'
        WHEN UPPER(PCH_MST_GROUP_NAME) ILIKE ('%Auto CAT Vendor%') THEN 'Auto CAT 3P'
        WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT IN ('Physical Damage') THEN 'Physical Damage'
        WHEN UPPER(PCH_MST_GROUP_NAME) = 'DIGITAL LOSS' THEN 'Digital'
        ELSE 'Other' END AS PCH_OPERATION
    ,CASE WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') AND AA_WORKER_REPORT.JOB_TITLE_DC ILIKE ('Associate Auto Adjuster%') THEN 'Express Auto'
    	      WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Claims Auto Express') THEN 'Express Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') AND AA_WORKER_REPORT.JOB_TITLE_DC ILIKE ('Auto Adjuster') THEN 'Core Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Claims Auto Core') THEN 'Core Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') AND AA_WORKER_REPORT.JOB_TITLE_DC ILIKE ('Sr. Auto Adjuster') THEN 'Complex Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Claims Auto Complex') THEN 'Complex Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_L11_TXT ILIKE ('Auto Claims Catastrophe') AND AA_WORKER_REPORT.JOB_TITLE_DC ILIKE ('Sr. Auto Adjuster') THEN 'CAT Complex Auto'
              WHEN AA_WORKER_REPORT.COST_CENTER_NM ILIKE ('% OVERNIGHT %') THEN 'Express Auto'
              WHEN AA_WORKER_REPORT.INDIV_FULL_NM = '-' AND UPPER(PCH_MST_GROUP_NAME) LIKE ('%GLASS%') THEN 'Glass and Roadside'
              WHEN AA_WORKER_REPORT.INDIV_FULL_NM = '-' AND UPPER(PCH_MST_GROUP_NAME) LIKE ('%ROADSD%') THEN 'Glass and Roadside'
            ELSE PCH_OPERATION END AS PCH_SEGMENT,
              AA_WORKER_REPORT.WORKER_PARTY_ID
	FROM PPNCCWH.CWH_CLAIMS.CV_LOSS LOS
	LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_CLAIM_USER_GROUP USER_GROUP ON LOS.PRI_CLM_HND_USR_GRP_SK = USER_GROUP.USR_GRP_SK
		AND LOS.FACT_EFFECTIVE_TS BETWEEN USER_GROUP.FACT_EFFECTIVE_TS
			AND USER_GROUP.FACT_EFFECTIVE_END_TS
	LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT AA_WORKER_REPORT ON UPPER(RIGHT(LOS.PRI_CLM_HND_EMP_NR, 5)) = AA_WORKER_REPORT.WORKER_PARTY_ID
	    AND AS_OF_DT >= DATE(AA_WORKER_REPORT.VALID_FROM_TS)
        AND AS_OF_DT < DATE(AA_WORKER_REPORT.VALID_TO_TS)
	WHERE 1=1
		AND LOS.FNOL_TS >= DATE_TRUNC('YEAR', CURRENT_DATE) - INTERVAL '3 YEARS'
		AND LOS.CUR_VER_IND = 'Y'
		AND LOS.PNC_LINE_OF_BUS_CD = 'AUT'
		AND LOS.LOSS_DOM_FGN_LOC_DC = 'STATE SIDE'
		AND MIGRATION_IND = 'N'
	)

	,FIRST_TOTAL_LOSS_ESTIMATE
AS (
	SELECT LDS.PNC_LOSS_SK
		,LDS.LOSS_DAMAGED_SUBJECT_SK
        ,LDS.LOSS_DAMAGED_SUBJECT_VER_SK
        ,LDS.INIT_EST_RECV_LOS_PROV_SK
        ,LDS.INIT_EST_RECV_LOS_PROV_VER_SK
		,ORG_PRV.PSP_ID_NR AS ORG_PRV_PSP_ID_NR
        ,LDS.LTE_EST_RECV_LOS_PROV_SK
        ,LDS.LTE_EST_RECV_LOS_PROV_VER_SK
		,LTE_PRV.PSP_ID_NR AS LTE_PRV_PSP_ID_NR
		,LDS.VEH_YR_NR AS VEH_YR_NR
		,LDS.VEH_MAKE_DC AS VEH_MAKE_DC
		,LDS.VEH_MDL_DC AS VEH_MDL_DC
        ,LDS.INIT_EST_RECV_TS AS FIRST_ESTIMATE_RECIEVED_TS
        ,CASE WHEN LDS.AUTO_CONF_TOT_LOSS_IND = 'Y' THEN LDS.FACT_EFFECTIVE_TS ELSE NULL END AS FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_TS
		,EST.EST_NET_AMT
		,CASE WHEN FIRST_ESTIMATE_RECIEVED_TS != FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_TS THEN 'N' ELSE 'Y' END AS FIRST_ESTIMATE_UPLOAD_IS_TOTALED_IND
		,CASE WHEN FIRST_ESTIMATE_RECIEVED_TS != FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_TS THEN DATEDIFF('DAY', FIRST_ESTIMATE_RECIEVED_TS, FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_TS) ELSE NULL END AS DAY_DIFF
		,CASE WHEN FIRST_ESTIMATE_RECIEVED_TS != FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_TS THEN DATEDIFF('HOUR', FIRST_ESTIMATE_RECIEVED_TS, FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_TS) ELSE NULL END AS HOUR_DIFF
        ,TO_CHAR(REQ.REC_EFF_TS, 'YYYY-MM-DD HH24') as SALVAGE_TIMESTAMP
        ,TO_CHAR(SVC.REC_EFF_TS, 'YYYY-MM-DD HH24') as APPR_TIMESTAMP
        ,CASE WHEN (REQ.COMB_ASGN_IND ='Y' OR SALVAGE_TIMESTAMP <= APPR_TIMESTAMP) THEN 'Y' ELSE 'N' END COMBO_IND
		,CASE
            WHEN LDS.INIT_EST_RECV_MOI_CTG_DC = 'FIELD PROVIDER' AND COMBO_IND = 'Y' THEN 'TOTAL LOSS EVALUATION'
            WHEN LDS.INIT_EST_RECV_MOI_CTG_DC = 'FIELD PROVIDER' AND COMBO_IND = 'N' THEN 'APPRAISER'
            WHEN LDS.INIT_EST_RECV_MOI_CTG_DC = 'FIELD INSPECTION STATION' THEN 'TOTAL LOSS EVALUATION'
                ELSE LDS.INIT_EST_RECV_MOI_CTG_DC 
            END AS FIRST_ESTIMATE_MOI_CTGY
        ,CASE
            WHEN LDS.LTE_EST_RECV_MOI_CTG_DC = 'FIELD PROVIDER' AND COMBO_IND = 'Y' THEN 'TOTAL LOSS EVALUATION'
            WHEN LDS.LTE_EST_RECV_MOI_CTG_DC = 'FIELD PROVIDER' AND COMBO_IND = 'N' THEN 'APPRAISER'
            WHEN LDS.LTE_EST_RECV_MOI_CTG_DC = 'FIELD INSPECTION STATION' THEN 'TOTAL LOSS EVALUATION'
                ELSE LDS.LTE_EST_RECV_MOI_CTG_DC 
            END AS LTE_ESTIMATE_MOI_CTGY
		,CASE WHEN LDS.AUTO_CONF_TOT_LOSS_IND = 'Y' THEN LTE_ESTIMATE_MOI_CTGY ELSE NULL END AS FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_MOI_CTG_DC
        ,CASE
            WHEN LDS.RECOM_MOI_1_NM = 'FIELD PROVIDER' AND COMBO_IND = 'Y' THEN 'TOTAL LOSS EVALUATION'
            WHEN LDS.RECOM_MOI_1_NM = 'FIELD PROVIDER' AND COMBO_IND = 'N' THEN 'APPRAISER'
            WHEN LDS.RECOM_MOI_1_NM = 'FIELD INSPECTION STATION' THEN 'TOTAL LOSS EVALUATION'
                ELSE LDS.RECOM_MOI_1_NM 
            END AS RECOM_MOI_1_NM
        ,CASE
            WHEN LDS.RECOM_MOI_2_NM = 'FIELD PROVIDER' AND COMBO_IND = 'Y' THEN 'TOTAL LOSS EVALUATION'
            WHEN LDS.RECOM_MOI_2_NM = 'FIELD PROVIDER' AND COMBO_IND = 'N' THEN 'APPRAISER'
            WHEN LDS.RECOM_MOI_2_NM = 'FIELD INSPECTION STATION' THEN 'TOTAL LOSS EVALUATION'
                ELSE LDS.RECOM_MOI_2_NM 
            END AS RECOM_MOI_2_NM
        ,CASE
            WHEN LDS.RECOM_MOI_3_NM = 'FIELD INSPECTION STATION' THEN 'TOTAL LOSS EVALUATION'
            WHEN LDS.RECOM_MOI_3_NM = 'FIELD PROVIDER' THEN 'APPRAISER'
                ELSE LDS.RECOM_MOI_3_NM 
            END AS RECOM_MOI_3_NM
		,LAST_DAY(FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_TS) AS FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM
		,(
			SELECT MAX(FACT_EFFECTIVE_TS)
			FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_DAMAGED_SUBJECT
			WHERE 1=1
				AND AUTO_CONF_TOT_LOSS_IND = 'Y' 
				AND DATE(FACT_EFFECTIVE_TS) <= CURRENT_DATE()
			) AS MAX_AS_OF_DT_AVAILABLE
    	,CASE 
			WHEN FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM BETWEEN ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, -11) AND MAX_AS_OF_DT_AVAILABLE THEN '12MM_CURR'
			WHEN FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM BETWEEN ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, -23) AND ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, -12) THEN '12MM_PRIOR'
			WHEN FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM <= ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, -36) THEN 'N/A'
			ELSE 'OUT_OF_RANGE'
			END AS TWELVE_MM_RANGE
		,CASE 
			WHEN DATE_TRUNC('MONTH', FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM) = DATE_TRUNC('MONTH', MAX_AS_OF_DT_AVAILABLE) THEN 'MONTH_CURRENT'
			WHEN DATE_TRUNC('MONTH', FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM) = DATE_TRUNC('MONTH', ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, -1)) THEN 'MONTH_ONE_PRIOR'
			WHEN DATE_TRUNC('MONTH', FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM) = DATE_TRUNC('MONTH', ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, -2)) THEN 'MONTH_TWO_PRIOR'
			WHEN DATE_TRUNC('MONTH', FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM) >= DATE_TRUNC('MONTH', ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, -12)) THEN 'WITHIN_LAST_12_MONTHS'
			ELSE 'OUT_OF_RANGE'
			END AS MONTH_RANGE
		,CASE 
			WHEN DATE_PART('YEAR', FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM) = DATE_PART('YEAR', MAX_AS_OF_DT_AVAILABLE) THEN 'YTD_CURR'
			WHEN DATE_PART('YEAR', FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM) = DATE_PART('YEAR', ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, -12)) THEN 'YTD_PRIOR'
			WHEN DATE_PART('YEAR', FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_EOM) = DATE_PART('YEAR', ADD_MONTHS(MAX_AS_OF_DT_AVAILABLE, -24)) THEN 'YTD_PRIOR_2'
			ELSE 'OUT_OF_RANGE'
			END AS YTD_RANGE
	FROM PPNCCWH.CWH_CLAIMS.CV_LOSS_DAMAGED_SUBJECT LDS
    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_SVC_RQST REQ ON REQ.LOSS_DAMAGED_SUBJECT_SK = LDS.LOSS_DAMAGED_SUBJECT_SK
        AND REQ.INIT_VER_IND = 'Y'
        AND REQ.SVC_RQST_CTGY_NM = 'SALVAGE'
        AND REQ.ORIGL_SVC_RQST_SCHED_QTY = 1
    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_SVC_RQST SVC ON SVC.LOSS_DAMAGED_SUBJECT_SK = LDS.LOSS_DAMAGED_SUBJECT_SK
        AND SVC.INIT_VER_IND = 'Y'
        AND SVC.SVC_RQST_CTGY_NM = 'APPRAISAL'
        AND SVC.ORIGL_SVC_RQST_SCHED_QTY = 1
	INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_EST EST ON EST.LOSS_DAMAGED_SUBJECT_VER_SK = LDS.LOSS_DAMAGED_SUBJECT_VER_SK
	INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PROVIDER ORG_PRV ON LDS.INIT_EST_RECV_LOS_PROV_VER_SK = ORG_PRV.LOSS_PROVIDER_VER_SK 
	LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PROVIDER LTE_PRV ON LDS.LTE_EST_RECV_LOS_PROV_VER_SK = LTE_PRV.LOSS_PROVIDER_VER_SK
	WHERE 1=1
		AND FIRST_ESTIMATE_RECIEVED_TS >= DATE_TRUNC('YEAR', CURRENT_DATE) - INTERVAL '2 YEARS'
		AND LDS.DEL_REC_IND = 'N'
		AND LDS.AUTO_CONF_TOT_LOSS_IND = 'Y'
    QUALIFY ROW_NUMBER() OVER (PARTITION BY LDS.PNC_LOSS_SK, LDS.LOSS_DAMAGED_SUBJECT_SK ORDER BY FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_TS ASC) = 1
	)
	
	,FIRST_TOTAL_LOSS_PAYMENT
AS (
	SELECT ALO.PNC_LOSS_SK
		,ALO.LOSS_DAMAGED_SUBJECT_SK
		,ALO.LOSS_DISBURSEMENT_SK
        ,ALO.LOSS_DISBURSEMENT_VER_SK
		,ALO.LOSS_MNTRY_TRANS_TYPE_DC
		,ALO.DISB_REQ_TS AS FIRST_TOTAL_LOSS_PAYMENT_TS
		,ALO.ALLOC_STD_INDM_AMT AS TOTAL_LOSS_PMNT_AMT
        ,DISB.DISB_CHCK_PAYEE_TXT
        ,PRV.SVC_PROV_NM AS SVC_PROV_NM
	FROM FIRST_TOTAL_LOSS_ESTIMATE
	LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_ALLOCATION ALO ON ALO.LOSS_DAMAGED_SUBJECT_SK = FIRST_TOTAL_LOSS_ESTIMATE.LOSS_DAMAGED_SUBJECT_SK
		AND FIRST_TOTAL_LOSS_PAYMENT_TS > FIRST_TOTAL_LOSS_ESTIMATE.FIRST_TOTAL_LOSS_ESTIMATE_RECIEVED_TS
    INNER JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_DISBURSEMENT DISB ON DISB.LOSS_DISBURSEMENT_SK = ALO.LOSS_DISBURSEMENT_SK
        AND DISB.CUR_VER_IND = 'Y'
    LEFT JOIN PPNCCWH.CWH_CLAIMS.CV_LOSS_PROVIDER PRV ON PRV.LOSS_PROVIDER_VER_SK = DISB.PAYEE_LOSS_PROVIDER_VER_SK
        AND PRV.SVC_PROV_NM = 'THE CROSS COUNTRY GROUP'
	WHERE 1=1
		AND ALO.FACT_EFFECTIVE_TS >= DATE_TRUNC('YEAR', CURRENT_DATE) - INTERVAL '2 YEARS'
		AND ALO.LOSS_MNTRY_TRANS_TYPE_DC = 'PAYMENT'
		AND ALO.LOSS_MNTRY_TRANS_SUBTYP_DC = '-' -- THIS IS AS CLOSE TO TOTAL LOSS PAYMENT
		AND ALO.ALLOC_TYPE_DC = 'INDEMNITY'
		AND ALO.ALLOC_BNFT_DC = 'VEHICLE'
		AND ALO.ALLOC_RSN_DC = 'STANDARD INDEMNITY'
		AND ALO.ACCT_ENTRY_ACTN_DC = 'SUBMITTED'
		AND ALO.ALLOC_USD_AMT > 0
        AND PRV.SVC_PROV_NM IS NULL
    QUALIFY ROW_NUMBER() OVER (PARTITION BY ALO.PNC_LOSS_SK, ALO.LOSS_DAMAGED_SUBJECT_SK ORDER BY ALO.DISB_REQ_TS ASC) = 1
	)
    
	,FNOL_TO_FIRST_TOTAL_LOSS_PAYMENT
AS (
	SELECT LOSS_DETAIL.PNC_LOSS_SK
		,FIRST_TOTAL_LOSS_PAYMENT.LOSS_DAMAGED_SUBJECT_SK
		--,PHYSICAL_DAMAGE_EXPOSURE.LOSS_EXPOSURE_SK
		,'FNOL TO FIRST TOTAL LOSS PAYMENT' AS ACTIVITY_NAME
		,LOSS_DETAIL.FNOL_TS AS ACTIVITY_START_TS
		,FIRST_TOTAL_LOSS_PAYMENT.FIRST_TOTAL_LOSS_PAYMENT_TS AS ACTIVITY_END_TS
		,DATEDIFF('DAY', ACTIVITY_START_TS, ACTIVITY_END_TS) AS CYCLE_TIME
	FROM LOSS_DETAIL
	LEFT JOIN FIRST_TOTAL_LOSS_ESTIMATE ON FIRST_TOTAL_LOSS_ESTIMATE.PNC_LOSS_SK = LOSS_DETAIL.PNC_LOSS_SK
	LEFT JOIN FIRST_TOTAL_LOSS_PAYMENT ON FIRST_TOTAL_LOSS_PAYMENT.PNC_LOSS_SK = FIRST_TOTAL_LOSS_ESTIMATE.PNC_LOSS_SK
		AND FIRST_TOTAL_LOSS_PAYMENT.LOSS_DAMAGED_SUBJECT_SK = FIRST_TOTAL_LOSS_ESTIMATE.LOSS_DAMAGED_SUBJECT_SK
	WHERE 1=1
	)


SELECT  
    L.PNC_LOSS_SK
    // MSAT
    ,MSAT.SURVEY_RESPONSE_ID
    ,MSAT.TTB_ADJ_MSAT_IND
    ,MSAT.SURVEY_RECORDED_CT_DT
    //
    // QUALITY --- DONE SEPARATELY
    -- , QUALITY.PNC_LOSS_SK
    -- , QUALITY.RPLC_RTNG_QTY
    -- , QUALITY.NON_RPLC_RTNG_QTY
    -- , QUALITY.DOES_NOT_MEET_RTNG_QTY
    -- , QUALITY.AUDIT_AS_OF_DT
    //
    , L.LOSS_ORIGL_OPEN_TS
    ---------- EMPLOYEE ATTRIBUTES ---------
    ,WORKER_RPT.WORKER_PARTY_ID AS WORKER_PARTY_ID
    ,WORKER_RPT.INDIV_FULL_NM 
    ,WORKER_RPT.MANAGER_LEVEL_NM AS MANAGER_NM
    ,WORKER_RPT.DIRECTOR_LEVEL_NM AS DIRECTOR_NM
    ,WORKER_RPT.AVP_LEVEL_NM AS AVP_LEVEL_NM
    // TENURE INFO
    ,adj_tenure_st.LAST_WORKER_HIRE_DT AS WORKER_HIRE_DT
    ,adj_tenure_st.ADJ_ST_DT AS ADJ_JOB_ST_DT
    ,IFF(TERMINATED_DT is null ,DATE(CURRENT_TIMESTAMP()),TERMINATED_DT) AS DATA_AS_OF_DATE
    ,cast((DATEDIFF(DAY,ADJ_JOB_ST_DT,IFF(TERMINATED_DT is null,(LAST_DAY(DATE_TRUNC(DAY,L.FACT_EFFECTIVE_DT))::DATE),TERMINATED_DT))/30.42) as decimal (10,1)) AS WORKER_ADJ_EXP_MONTH
    //
    
    ,WORKER_RPT.LOCATION_ROLLUP_CD
    ,WORKER_RPT.JOB_TITLE_DC
    ,WORKER_RPT.COST_CENTER_L11_TXT
    ,WORKER_RPT.ORGANIZATION_UNIT_CD
    ,WORKER_RPT.ORGANIZATION_UNIT_NM
    ,WORKER_RPT.DIRECTOR_LEVEL_NM
    ,WORKER_RPT.MANAGER_LEVEL_NM
    ,UG.RSRC_LEV_12_GRP_NM
    ------------ SCOTT SEGMENTATION -------------
    ,CASE
                ------------- PROPERTY GROUPS ----------------------------------
                WHEN (JOB_TITLE_DC IN 
                    ('Associate Property Adjuster','Property Adjuster')   
                    AND COST_CENTER_L11_TXT = 'Property Express Teams'
                    ) THEN 'Property Express'
                WHEN (JOB_TITLE_DC IN 
                    ('Sr. Property Adjuster','Property Adjuster Specialist')   
                    AND COST_CENTER_L11_TXT = 'Property Core'
                    ) THEN 'Property Core'
                WHEN (JOB_TITLE_DC IN 
                    ('Sr. Property Adjuster','Property General Adjuster','Property Adjuster Specialist')   
                    AND COST_CENTER_L11_TXT = 'Property Complex'
                    ) THEN 'Property Complex'
                WHEN (JOB_TITLE_DC IN 
                    ('Property Adjuster','Property Adjuster Specialist')   
                    AND COST_CENTER_L11_TXT = 'Property Claims Catastrophe'
                    ) THEN 'Property DCT_CAT'
                WHEN (GRP_NM LIKE '%Prop CAT Alacrity%'  OR
                     GRP_NM LIKE '%Prop CAT Allcat%'    OR
                     GRP_NM LIKE '%Prop CAT Davies%'    OR
                     GRP_NM LIKE '%Prop CAT Crawford%'  OR
                     PRI_CLM_HND_UNIT_NR IN ('6763','6792','6728','6726','6725') OR 
                     PRI_CLM_HND_UNIT_NR IN ('1193','922','968','6717','6703','6716','950','6785','960','6718','6995','6994','6993','6992','6991') OR 
                     PRI_CLM_HND_UNIT_NR IN ('6798','6797','6793','882','886') OR 
                     PRI_CLM_HND_UNIT_NR IN ('6697','6698','669')
                    ) THEN 'Property DCT_CAT_3P' 
                WHEN COST_CENTER_L11_TXT = 'Property Express Teams' THEN 'Property Express'
                WHEN COST_CENTER_L11_TXT = 'Property Complex' THEN 'Property Complex'
                WHEN COST_CENTER_L11_TXT = 'Property Core' THEN 'Property Core'
                WHEN COST_CENTER_L11_TXT = 'Property Claims Catastrophe' THEN 'Property DCT_CAT'
    
                ------------- NON-INJURY GROUPS ----------------------------------
                WHEN COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') AND JOB_TITLE_DC ILIKE ANY ('%Associate Auto Adjuster%')
                    THEN 'Non-Injury Express'
                WHEN JOB_TITLE_DC ILIKE ANY ('%Associate Auto Adjuster%')
                    THEN 'Non-Injury Express'
                WHEN ORGANIZATION_UNIT_NM ILIKE ANY ('% OVERNIGHT %','%GLASS AND ROADSIDE%','Auto Claims Express%')
                    THEN 'Non-Injury Express'
                WHEN COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') AND JOB_TITLE_DC ILIKE ANY ('Auto Adjuster%')
                    THEN 'Non-Injury Core'
                WHEN JOB_TITLE_DC ILIKE ANY ('Auto Adjuster%')
                    THEN 'Non-Injury Core'
                WHEN COST_CENTER_L11_TXT ILIKE ('Auto Non Injury') AND JOB_TITLE_DC = 'Sr. Auto Adjuster'
                    THEN 'Non-Injury Complex'
                WHEN (JOB_TITLE_DC = 'Sr. Auto Adjuster'
                    AND ORGANIZATION_UNIT_CD <> '26310') -- ATF Unit Code
                    THEN 'Non-Injury Complex'
                WHEN ORGANIZATION_UNIT_NM ILIKE ('Auto Claims Complex%')
                    THEN 'Non-Injury Complex'
                WHEN (JOB_TITLE_DC IN ('Sr. Auto Adjuster','Theft and Fire Adjuster') 
                    AND ORGANIZATION_UNIT_CD = '26310') -- ATF Unit Code
                    THEN 'Non-Injury ATF'
                WHEN COST_CENTER_L11_TXT = 'ATF'
                    THEN 'Non-Injury ATF'
               
                --------------- INJURY GROUPS --------------------------
                WHEN ORGANIZATION_UNIT_NM ILIKE ('%Early Settlement%')
                    THEN 'Injury Early Settlement'
                WHEN COST_CENTER_L11_TXT = 'Auto Injury' 
                    AND UPPER(COST_CENTER_L12_TXT) ILIKE ANY ('%3P%', '%3RD%') and JOB_TITLE_DC = 'Injury Adjuster'
                    THEN 'Injury Early Settlement'
                WHEN ORGANIZATION_UNIT_NM ILIKE ('%Attorney%') AND JOB_TITLE_DC = 'Sr. Injury Adjuster'
                    THEN 'Injury Attorney Rep'
                WHEN COST_CENTER_L11_TXT = 'Auto Injury'
                    AND UPPER(COST_CENTER_L12_TXT) ILIKE ANY ('%3P%', '%3RD%') and JOB_TITLE_DC = 'Sr. Injury Adjuster'
                    THEN 'Injury Attorney Rep' 
                -- WHEN w.JOB_TITLE_DC = 'Injury Adjuster'
                --     THEN 'Early Settlement'
                -- WHEN w.JOB_TITLE_DC = 'Sr. Injury Adjuster'
                --     THEN 'Attorney Rep'
                WHEN JOB_TITLE_DC = 'Injury Examiner'
                    THEN 'Injury Examiner'
                ELSE 'Other Role'
           END AS Segment
    
            ,CASE
                WHEN JOB_TITLE_DC IN (
                     'Injury Adjuster'
                    ,'Sr. Injury Adjuster'
                    ,'Injury Examiner')                             THEN 'INJURY'
                WHEN JOB_TITLE_DC IN (
                     'Associate Auto Adjuster'
                    ,'Associate Auto Adjuster - NX - Rotation'
                    ,'Associate Auto Adjuster - PHX'
                    ,'Auto Adjuster'
                    ,'Auto Adjuster I'
                    ,'Auto Adjuster II'
                    ,'Auto Adjuster III'
                    ,'Sr. Auto Adjuster'
                    ,'Theft and Fire Adjuster')                     THEN 'NON-INJURY'
                ELSE NULL
             END AS INJ_IND
            ,CASE
                WHEN COST_CENTER_L11_TXT = 'Auto Injury' AND UPPER(COST_CENTER_L12_TXT) ILIKE ANY ('%1P%', '%1ST%')
                    THEN 'First Party Injury'
                WHEN COST_CENTER_L11_TXT = 'Auto Injury' AND UPPER(COST_CENTER_L12_TXT) ILIKE ANY ('%3P%', '%3RD%')
                    THEN 'Third Party Injury'
            ELSE NULL
            END AS FIRST_PARTY_IND
            ,CASE
                WHEN COST_CENTER_L11_TXT ILIKE ('Auto Claims Catastrophe') AND JOB_TITLE_DC ILIKE ANY ('%Auto Adjuster%')
                    THEN 'CAT Auto'
                ELSE NULL
                END AS CAT_AUTO
    ----- end of Scott segmentation -----
    ------- END OF EMPLOYEE ATTRIBUTES --------
     , COALESCE(E.FCWP_EFFECTIVE_TS, F.LOSS_ORIGL_CLOSE_TS) FCWP_EFFECTIVE_TS -- THERE ARE SOME INSTANCES WHERE THERE IS NOT A FCWP TIMESTAMP
     ----- LOOKING AT AN AGGREGATE OF THESE METRICS OVER FNOL TO FCWP ------
     , AVG(PENDING.XPO_PENDING) AVG_XPO_PENDING
     , MIN(PENDING.XPO_PENDING) MIN_XPO_PENDING
     , MAX(PENDING.XPO_PENDING) MAX_XPO_PENDING
     , STDDEV(PENDING.XPO_PENDING) STDEV_XPO_PENDING

    , AVG(EXPOSURES.ORIG_OPENS) AVG_ORIG_OPENS
    , AVG(EXPOSURES.REOPENS) AVG_REOPENS
    , AVG(EXPOSURES.ORIG_CLOSES) AVG_ORIG_CLOSES
    , SUM(EXPOSURES.ORIG_CLOSES) TOTAL_ORIG_CLOSES
    , AVG(EXPOSURES.RECLOSES) AVG_RECLOSES
    , SUM(EXPOSURES.RECLOSES) TOTAL_RECLOSES
    , AVG(EXPOSURES.TRANSFER_INS) AVG_TRANSFER_INS
    , AVG(EXPOSURES.TRANSFER_OUTS) AVG_TRANSFER_OUTS
    , AVG(EXPOSURES.DELETES) AVG_DELETES
    , (AVG_TRANSFER_INS - AVG_TRANSFER_OUTS) AVG_XPO_TRNF_DELTA
    , (AVG_ORIG_OPENS + AVG_TRANSFER_INS - AVG_TRANSFER_OUTS) AVG_NET_OPENS
    , AVG(hoursworked.WORKHOURS_TOTAL_DAY) AVG_WORKHOURS_DAY
    , CALLS.* EXCLUDE PNC_LOSS_SK
    , COMMS.* EXCLUDE PNC_LOSS_SK
    , CASE WHEN SUM(ANSWER_RATE.CALLS) > 0 THEN SUM(ANSWER_RATE.ANSWERED) / SUM(ANSWER_RATE.CALLS) ELSE NULL END AS ANSWER_RATE_PERC
    , CASE WHEN SUM(ADHERENCE.SCHEDULE_TIME_QTY) > 0 THEN SUM(ADHERENCE.TIME_IN_ADHERENCE_QTY) / SUM(ADHERENCE.SCHEDULE_TIME_QTY) END AS ADHERENCE_PERC
    , CASE WHEN SUM(ADHERENCE.SCHEDULE_TIME_QTY) > 0 THEN SUM(ADHERENCE.OPEN_TIME_QTY) / SUM(ADHERENCE.SCHEDULE_TIME_QTY) END AS CONFORMANCE_PERC

    , DATEDIFF(HOUR, OCC.LOSS_ORIGL_OPEN_TS, OCC.LOSS_ORIGL_CLOSE_TS)/24 TOTAL_DAYS_TO_CLOSE 
    , OTP.CYCLE_TIME_DAYS/24 TOTAL_DAYS_TO_PAY 
    , FNOL_TO_FIRST_TOTAL_LOSS_PAYMENT.CYCLE_TIME AS TOTAL_DAYS_OPEN_TO_FIRST_PYMT
    
    ----------- IF INTEGRATING QUALITY DATA ----------
    -- , NVL(Q.RPLC_RTNG_QTY, 0) RPLC_RTNG_QTY
    -- , NVL(Q.NON_RPLC_RTNG_QTY, 0) NON_RPLC_RTNG_QTY
    -- , NVL(Q.DOES_NOT_MEET_RTNG_QTY, 0) DOES_NOT_MEET_RTNG_QTY
    -- , NVL(C.OPEN_CLAIM_COUNT, 0) OPEN_CLAIM_COUNT
  

FROM PPNCCWH.CWH_CLAIMS.CV_LOSS L
INNER JOIN MSAT ON MSAT.MSAT_PNC_LOSS_SK = L.PNC_LOSS_SK
--inner JOIN QUALITY ON QUALITY.PNC_LOSS_SK = L.PNC_LOSS_SK
LEFT JOIN ( 
    ---- GRABBING FIRST CLOSE WITH PAY TIMESTAMP USED FOR JOIN ---- 
    SELECT PNC_LOSS_SK, MIN(FACT_EFFECTIVE_TS) FCWP_EFFECTIVE_TS
    FROM PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS_EXPOSURE
    WHERE CUR_VER_IND = 'Y' AND XPO_FCWP_QTY = 1
    GROUP BY ALL
    ) E ON E.PNC_LOSS_SK = L.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'
LEFT JOIN ( 
    ---- GRABBING FIRST CLOSE TIMESTAMP USED FOR JOIN ---- 
    SELECT PNC_LOSS_SK, MIN(LOSS_ORIGL_CLOSE_TS) LOSS_ORIGL_CLOSE_TS
    FROM PPNCCWH.CWH_CLAIMS_NRT.CV_LOSS
    WHERE CUR_VER_IND = 'Y' 
    GROUP BY ALL
    ) F ON F.PNC_LOSS_SK = L.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'
LEFT JOIN ORIGINAL_CLAIM_CLOSE OCC ON OCC.PNC_LOSS_SK = L.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'
LEFT JOIN OPEN_TO_FIRST_PAYMENT OTP ON OTP.PNC_LOSS_SK = L.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'
LEFT JOIN IPENTPNCENTERPRISE.ENTHR_TO_ALL.SV_M_CWF_DM_WORKER_RPT WORKER_RPT ON RIGHT(UPPER(L.PRI_CLM_HND_EMP_NR), 5) = WORKER_RPT.WORKER_PARTY_ID AND L.FACT_EFFECTIVE_TS BETWEEN WORKER_RPT.VALID_FROM_TS AND WORKER_RPT.VALID_TO_TS
LEFT JOIN pending ON WORKER_RPT.WORKER_PARTY_ID = pending.WORKER_PARTY_ID AND PENDING.AS_OF_DT BETWEEN L.FNOL_DT AND FCWP_EFFECTIVE_TS --L.LOSS_ORIGL_CLOSE_TS --FCWP_EFFECTIVE_TS
LEFT JOIN hoursworked on WORKER_RPT.WORKER_PARTY_ID = hoursworked.WORKER_PARTY_ID AND HOURSWORKED.AS_OF_DT BETWEEN L.FNOL_DT AND FCWP_EFFECTIVE_TS--L.LOSS_ORIGL_CLOSE_TS --FCWP_EFFECTIVE_TS
LEFT JOIN adj_tenure_st ON WORKER_RPT.WORKER_PARTY_ID = adj_tenure_st.WORKER_PARTY_ID
LEFT JOIN EXPOSURES on WORKER_RPT.WORKER_PARTY_ID = EXPOSURES.EMP_NR AND EXPOSURES.AS_OF_DT BETWEEN L.FNOL_DT AND FCWP_EFFECTIVE_TS--L.LOSS_ORIGL_CLOSE_TS --FCWP_EFFECTIVE_TS
LEFT JOIN PPNCCWH.CWH_CLAIMS_NRT.CV_CLAIM_USER_GROUP UG ON L.PRI_CLM_HND_USR_GRP_SK = UG.USR_GRP_SK AND L.FACT_EFFECTIVE_TS BETWEEN UG.FACT_EFFECTIVE_TS AND UG.FACT_EFFECTIVE_END_TS
LEFT JOIN CALLS ON CALLS.PNC_LOSS_SK = L.PNC_LOSS_SK 
LEFT JOIN COMMS ON COMMS.PNC_LOSS_SK = L.PNC_LOSS_SK
LEFT JOIN ANSWER_RATE ON WORKER_RPT.WORKER_PARTY_ID = ANSWER_RATE.WORKER_PARTY_ID AND ANSWER_RATE.INBD_TRANS_DT BETWEEN L.FNOL_DT AND FCWP_EFFECTIVE_TS --L.LOSS_ORIGL_CLOSE_TS --FCWP_EFFECTIVE_TS
LEFT JOIN ADHERENCE ON WORKER_RPT.WORKER_PARTY_ID = ADHERENCE.WORKER_PARTY_ID AND ADHERENCE.AS_OF_DT BETWEEN L.FNOL_DT AND FCWP_EFFECTIVE_TS--L.LOSS_ORIGL_CLOSE_TS --FCWP_EFFECTIVE_TS
LEFT JOIN FNOL_TO_FIRST_TOTAL_LOSS_PAYMENT ON FNOL_TO_FIRST_TOTAL_LOSS_PAYMENT.PNC_LOSS_SK=L.PNC_LOSS_SK AND L.CUR_VER_IND = 'Y'
WHERE 1=1
    AND L.CUR_VER_IND = 'Y'
    --AND SEGMENT in ('Non-Injury ATF', 'Non-Injury Express', 'Non-Injury Core', 'Non-Injury Complex')
    AND WORKER_RPT.MANAGEMENT_CATEGORY_CD = 'Individual Contributor' -- Filtering out managers, directors, etc
    AND JOB_TITLE_DC ILIKE ANY ('%Adjuster%','%Subrogation%','%Examiner%', '%Contractor%') 
    AND ORGANIZATION_UNIT_NM NOT ILIKE '%OVERNIGHT%' 
GROUP BY ALL
ORDER BY 3,1
-- )
-- ;
-- SELECT * FROM PEND ; 
