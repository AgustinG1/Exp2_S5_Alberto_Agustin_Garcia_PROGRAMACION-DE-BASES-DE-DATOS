SET SERVEROUTPUT ON;

DECLARE
    -- Variables para proceso paramétrico (Año dinámico)
    v_anno_proceso    NUMBER := EXTRACT(YEAR FROM SYSDATE);
    v_porc_aporte     NUMBER;
    v_monto_aporte    NUMBER;
    
    -- Variables de control y auditoría
    v_cont_procesados NUMBER := 0;
    v_total_esperado  NUMBER := 0;

    CURSOR c_transacciones IS
        SELECT cli.numrun, cli.dvrun, tar.nro_tarjeta, tra.nro_transaccion,
               tra.fecha_transaccion, ttp.nombre_tptran_tarjeta AS tipo_transaccion,
               tra.monto_total_transaccion
        FROM cliente cli
        JOIN tarjeta_cliente tar ON cli.numrun = tar.numrun
        JOIN transaccion_tarjeta_cliente tra ON tar.nro_tarjeta = tra.nro_tarjeta
        JOIN tipo_transaccion_tarjeta ttp ON tra.cod_tptran_tarjeta = ttp.cod_tptran_tarjeta
        WHERE EXTRACT(YEAR FROM tra.fecha_transaccion) = v_anno_proceso
          AND ttp.nombre_tptran_tarjeta IN ('Avance en Efectivo', 'Súper Avance en Efectivo');

    e_proceso_incompleto EXCEPTION;

BEGIN
    -- 1. Limpieza de tablas de destino 
    EXECUTE IMMEDIATE 'TRUNCATE TABLE detalle_aporte_sbif';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE resumen_aporte_sbif';

    -- 2. Conteo inicial para validación de Commit
    SELECT COUNT(*) INTO v_total_esperado
    FROM transaccion_tarjeta_cliente tra
    JOIN tipo_transaccion_tarjeta ttp ON tra.cod_tptran_tarjeta = ttp.cod_tptran_tarjeta
    WHERE EXTRACT(YEAR FROM tra.fecha_transaccion) = v_anno_proceso
      AND ttp.nombre_tptran_tarjeta IN ('Avance en Efectivo', 'Súper Avance en Efectivo');

    DBMS_OUTPUT.PUT_LINE('==========================================');
    DBMS_OUTPUT.PUT_LINE('INICIO PROCESO APORTES SBIF - AÑO: ' || v_anno_proceso);
    DBMS_OUTPUT.PUT_LINE('Registros detectados para procesar: ' || v_total_esperado);
    DBMS_OUTPUT.PUT_LINE('==========================================');

    -- 3. Carga de Tabla DETALLE_APORTE_SBIF
    FOR r IN c_transacciones LOOP
        BEGIN
            -- Búsqueda de porcentaje por tramo (Manejo de NO_DATA_FOUND)
            SELECT porc_aporte_sbif 
            INTO v_porc_aporte
            FROM tramo_aporte_sbif
            WHERE r.monto_total_transaccion BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN 
                v_porc_aporte := 0;
        END;

        -- Cálculo con redondeo a entero según requerimiento
        v_monto_aporte := ROUND(r.monto_total_transaccion * v_porc_aporte / 100);

        INSERT INTO detalle_aporte_sbif (
            numrun, dvrun, nro_tarjeta, nro_transaccion,
            fecha_transaccion, tipo_transaccion, monto_transaccion, aporte_sbif
        ) VALUES (
            r.numrun, r.dvrun, r.nro_tarjeta, r.nro_transaccion,
            r.fecha_transaccion, r.tipo_transaccion, r.monto_total_transaccion, v_monto_aporte
        );
        
        v_cont_procesados := v_cont_procesados + 1;
    END LOOP;

    -- 4. Carga de Tabla RESUMEN_APORTE_SBIF 
    INSERT INTO resumen_aporte_sbif (
        mes_anno, tipo_transaccion, monto_total_transacciones, aporte_total_abif
    )
    SELECT TO_CHAR(fecha_transaccion, 'MMYYYY'), tipo_transaccion, SUM(monto_transaccion), SUM(aporte_sbif)
    FROM detalle_aporte_sbif
    GROUP BY TO_CHAR(fecha_transaccion, 'MMYYYY'), tipo_transaccion;

    -- 5. Validación final y Confirmación de Transacción
    IF v_cont_procesados = v_total_esperado AND v_total_esperado > 0 THEN
        COMMIT;
        DBMS_OUTPUT.PUT_LINE('ESTADO: Proceso finalizado exitosamente.');
        DBMS_OUTPUT.PUT_LINE('DETALLE: ' || v_cont_procesados || ' registros insertados.');
    ELSIF v_total_esperado = 0 THEN
        DBMS_OUTPUT.PUT_LINE('ESTADO: Sin datos para procesar en el año ' || v_anno_proceso);
    ELSE
        RAISE e_proceso_incompleto;
    END IF;

EXCEPTION
    WHEN e_proceso_incompleto THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('ERROR: Inconsistencia en el proceso. Esperados: ' || v_total_esperado || ' - Procesados: ' || v_cont_procesados);
    WHEN OTHERS THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('ERROR CRÍTICO NO CONTROLADO: ' || SQLERRM);
END;
/

-- Consultas de Verificación Final
SELECT 'Detalle' as Tabla, COUNT(*) as Registros FROM detalle_aporte_sbif
UNION ALL
SELECT 'Resumen' as Tabla, COUNT(*) as Registros FROM resumen_aporte_sbif;

SELECT mes_anno, tipo_transaccion, monto_total_transacciones, aporte_total_abif 
FROM resumen_aporte_sbif 
ORDER BY mes_anno, tipo_transaccion;