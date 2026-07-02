import os
import sys
import argparse
import psycopg2
from psycopg2 import sql
from psycopg2.extensions import ISOLATION_LEVEL_AUTOCOMMIT
from pathlib import Path
import re
import statistics

def generate_summary(directory_path, suffix="", header_name="total_time_miliseconds", out_filename="summary.txt", title_desc="ESTATÍSTICAS"):
    target_dir = Path(directory_path)

    if not target_dir.exists() or not target_dir.is_dir():
        print(f"Erro: O diretório '{directory_path}' não foi encontrado.")
        return

    # Expressão regular ajustada para ler o cabeçalho correto consoante o ficheiro
    time_pattern = re.compile(rf"{header_name}\s*\n-+\s*\n\s*([0-9]+\.[0-9]+)")

    results = {}

    for filepath in target_dir.glob("q*a_memo.sql*.txt"):
        # Filtra os ficheiros consoante o sufixo pedido (_planning, _execution ou o original)
        if suffix:
            if not filepath.name.endswith(suffix + ".txt"):
                continue
        else:
            if filepath.name.endswith("_planning.txt") or filepath.name.endswith("_execution.txt"):
                continue

        query_name = filepath.name.split('_')[0]
        
        with open(filepath, 'r', encoding='utf-8') as f:
            content = f.read()
            
        matches = time_pattern.findall(content)
        times = [float(match) for match in matches]

        if times:
            results[query_name] = times

    all_txt_name = f"all{suffix}.txt"
    all_txt_path = target_dir / all_txt_name
    all_times = []
    
    if all_txt_path.exists():
        with open(all_txt_path, 'r', encoding='utf-8') as f:
            content = f.read()
        matches = time_pattern.findall(content)
        all_times = [float(match) for match in matches]

    if not results and not all_times:
        return

    query_means = {}
    summary_path = target_dir / out_filename
    
    with open(summary_path, 'w', encoding='utf-8') as f:
        if results:
            header = f"{'Query':<10} | {'Count':<7} | {'Min (ms)':<10} | {'Max (ms)':<10} | {'Média (ms)':<10} | {'Desvio Pad (ms)':<10}"
            f.write("-" * 75 + "\n")
            f.write(f"{title_desc} - POR QUERY INDIVIDUAL\n")
            f.write("-" * 75 + "\n")
            f.write(header + "\n")
            f.write("-" * 75 + "\n")

            for query in sorted(results.keys()):
                times = results[query]
                count = len(times)
                t_min = min(times)
                t_max = max(times)
                t_mean = statistics.mean(times)
                t_std = statistics.stdev(times) if count > 1 else 0.0

                query_means[query] = t_mean
                row = f"{query:<10} | {count:<7} | {t_min:<10.3f} | {t_max:<10.3f} | {t_mean:<10.3f} | {t_std:<10.3f}"
                f.write(row + "\n")
                
            f.write("\n" + "-" * 75 + "\n")
            f.write(f"{title_desc} - GLOBAIS (Baseadas nas médias individuais)\n")
            f.write("=" * 75 + "\n")
            
            all_means = list(query_means.values())
            if all_means:
                global_mean = statistics.mean(all_means)
                global_stdev = statistics.stdev(all_means) if len(all_means) > 1 else 0.0
                max_query = max(query_means, key=query_means.get)
                min_query = min(query_means, key=query_means.get)
                
                f.write(f"{'Média Global de todas as Queries:':<35} {global_mean:.3f} ms\n")
                f.write(f"{'Desvio Padrão das Médias:':<35} {global_stdev:.3f} ms\n")
                f.write(f"{'Query com MAIOR média:':<35} {max_query} ({query_means[max_query]:.3f} ms)\n")
                f.write(f"{'Query com MENOR média:':<35} {min_query} ({query_means[min_query]:.3f} ms)\n")

        if all_times:
            count = len(all_times)
            t_min = min(all_times)
            t_max = max(all_times)
            t_mean = statistics.mean(all_times)
            t_std = statistics.stdev(all_times) if count > 1 else 0.0

            f.write("\n" + "-" * 75 + "\n")
            f.write(f"{title_desc} - EXECUÇÃO SIMULTÂNEA ({all_txt_name})\n")
            f.write("=" * 75 + "\n")
            f.write(f"{'Contagem de Execuções:':<35} {count}\n")
            f.write(f"{'Tempo Mínimo:':<35} {t_min:.3f} ms\n")
            f.write(f"{'Tempo Máximo:':<35} {t_max:.3f} ms\n")
            f.write(f"{'Tempo Médio:':<35} {t_mean:.3f} ms\n")
            f.write(f"{'Desvio Padrão:':<35} {t_std:.3f} ms\n")
            
    print(f" -> Relatório gerado: {out_filename}")


DB_CONFIG = {
    "host": "localhost",
    "port": 5432,
    "dbname": "optd",
    "user": "optd",
    "password": "password"
}

CYAN, YELLOW, RED, GREEN, RESET = "\033[96m", "\033[93m", "\033[91m", "\033[92m", "\033[0m"

def print_color(text, color):
    print(f"{color}{text}{RESET}")

def execute_sql_file(cursor, filepath):
    if not os.path.exists(filepath):
        print_color(f"[ERRO] Ficheiro não encontrado: {filepath}", RED)
        sys.exit(1)
    cursor.execute(open(filepath, "r", encoding='utf-8',newline='\n').read()) 

def write_psql_format(file_handle, time_value, header="total_time_miliseconds"):
    file_handle.write(f" {header} \n")
    file_handle.write("-" * len(header) + "\n")
    file_handle.write(f"           {time_value:.3f}\n")
    file_handle.write("(1 row)\n\n")

def split_sql_safely(sql_text):
    comandos = []
    buffer = []
    in_do_block = False
    for line in sql_text.splitlines():
        buffer.append(line)
        if '$$' in line:
            in_do_block = not in_do_block
        if line.strip().endswith(';') and not in_do_block:
            comandos.append('\n'.join(buffer))
            buffer = []
    if buffer and ''.join(buffer).strip():
        comandos.append('\n'.join(buffer))
    return comandos

def main(data_path, sql_files, output_dir, n_iterations):
    Path(output_dir).mkdir(parents=True, exist_ok=True)

    print_color("A tentar ligar à base de dados...", CYAN)
    try:
        conn = psycopg2.connect(**DB_CONFIG)
        conn.set_isolation_level(ISOLATION_LEVEL_AUTOCOMMIT)
        cursor = conn.cursor()
    except Exception as e:
        print_color(f"[ERRO FATAL] Não foi possível ligar ao PostgreSQL: {e}", RED)
        sys.exit(1)

    print_color("A executar o modelo de custos base...", CYAN)
    execute_sql_file(cursor, f"{sql_files}/postgres/uuid_cost_model.sql")
    execute_sql_file(cursor, f"{sql_files}/memo_uuid.sql")
    execute_sql_file(cursor, f"{sql_files}/postgres/aux_tables.sql")

    target_folder = Path(f"{data_path}/jobInsertsv2")
    files = [f for f in target_folder.iterdir() if f.is_file() and f.name.endswith('.sql')]

    exploration_sql_path = f"{sql_files}/postgres/backup_exploration.sql"
    with open(exploration_sql_path, 'r', encoding='utf-8') as f:
        exploration_sql = f.read()

    comandos_exploracao = split_sql_safely(exploration_sql)
    planning_pattern = re.compile(r"Planning Time:\s*([0-9.]+)\s*ms")
    execution_pattern = re.compile(r"Execution Time:\s*([0-9.]+)\s*ms")

    # =====================================================================
    # BLOCO 1: TESTAR CADA QUERY INDIVIDUALMENTE
    # =====================================================================
    for file_path in files:
        file_name = file_path.name
        output_file_total = Path(output_dir) / f"{file_name}.txt"
        output_file_plan  = Path(output_dir) / f"{file_name}_planning.txt"
        output_file_exec  = Path(output_dir) / f"{file_name}_execution.txt"
        
        print_color(f"\n========================================", YELLOW)
        print_color(f"A processar ficheiro: {file_name}", YELLOW)
        print_color(f"========================================", YELLOW)

        print("  -> A preparar schema/dados iniciais...")
        execute_sql_file(cursor, f"{sql_files}/restore.sql")
    
        try:
            execute_sql_file(cursor, str(file_path))
        except Exception as e:
            print_color(f"  [ERRO] Falha na preparação do {file_name}: {e}", RED)
            continue

        print(f"  -> A executar {n_iterations} iterações...")
        
        with open(output_file_total, "w", encoding="utf-8") as ftot, \
             open(output_file_plan, "w", encoding="utf-8") as fplan, \
             open(output_file_exec, "w", encoding="utf-8") as fexec:
            
            for i in range(n_iterations):
                del conn.notices[:]
                
                iter_planning_time = 0.0
                iter_execution_time = 0.0
                iter_total_time = None

                for comando in comandos_exploracao:
                    if not comando.strip(): continue
                    cursor.execute(comando)
                    
                    if cursor.description is not None:
                        for linha in cursor.fetchall():
                            texto = linha[0]
                            match_plan = planning_pattern.search(texto)
                            if match_plan: iter_planning_time += float(match_plan.group(1))
                            match_exec = execution_pattern.search(texto)
                            if match_exec: iter_execution_time += float(match_exec.group(1))

                    while conn.notices:
                        notice = conn.notices.pop(0)
                        if 'TIME_RESULT:' in notice:
                            iter_total_time = float(notice.split('TIME_RESULT:')[1].strip())
                        elif 'PLAN_OUTPUT:' in notice:
                            match_plan = planning_pattern.search(notice)
                            if match_plan: iter_planning_time += float(match_plan.group(1))
                            match_exec = execution_pattern.search(notice)
                            if match_exec: iter_execution_time += float(match_exec.group(1))

                # Escreve os resultados independentes nos seus respetivos ficheiros
                if iter_total_time is not None:
                    write_psql_format(ftot, iter_total_time, "total_time_miliseconds")
                write_psql_format(fplan, iter_planning_time, "planning_time_miliseconds")
                write_psql_format(fexec, iter_execution_time, "execution_time_miliseconds")
                
                cursor.execute("VACUUM expression, expression_input, expression_scalar, memo_group;")

    # =====================================================================
    # BLOCO 2: TESTAR TODAS AS QUERIES EM SIMULTÂNEO
    # =====================================================================
    print_color(f"\n========================================", YELLOW)
    print_color(f"Executar com todos os planos lógicos em simultâneo", YELLOW)
    print_color(f"========================================", YELLOW)

    execute_sql_file(cursor, f"{sql_files}/restore.sql")

    for file_path in files:
        file_name = file_path.name
        try:
            execute_sql_file(cursor, str(file_path))
        except Exception as e:
            print_color(f"  [ERRO] Falha na preparação do {file_name}: {e}", RED)
            sys.exit(1)

    print(f"  -> A executar {n_iterations} iterações simultâneas...")
    all_output_tot = Path(output_dir) / "all.txt"
    all_output_plan = Path(output_dir) / "all_planning.txt"
    all_output_exec = Path(output_dir) / "all_execution.txt"

    with open(all_output_tot, "w", encoding="utf-8") as ftot, \
         open(all_output_plan, "w", encoding="utf-8") as fplan, \
         open(all_output_exec, "w", encoding="utf-8") as fexec:
        
        for i in range(n_iterations):
            del conn.notices[:]
            iter_planning_time = 0.0
            iter_execution_time = 0.0
            iter_total_time = None

            for comando in comandos_exploracao:
                if not comando.strip(): continue
                cursor.execute(comando)
                
                if cursor.description is not None:
                    for linha in cursor.fetchall():
                        texto = linha[0]
                        match_plan = planning_pattern.search(texto)
                        if match_plan: iter_planning_time += float(match_plan.group(1))
                        match_exec = execution_pattern.search(texto)
                        if match_exec: iter_execution_time += float(match_exec.group(1))

                while conn.notices:
                    notice = conn.notices.pop(0)
                    if 'TIME_RESULT:' in notice:
                        iter_total_time = float(notice.split('TIME_RESULT:')[1].strip())
                    elif 'PLAN_OUTPUT:' in notice:
                        match_plan = planning_pattern.search(notice)
                        if match_plan: iter_planning_time += float(match_plan.group(1))
                        match_exec = execution_pattern.search(notice)
                        if match_exec: iter_execution_time += float(match_exec.group(1))

            if iter_total_time is not None:
                write_psql_format(ftot, iter_total_time, "total_time_miliseconds")
            write_psql_format(fplan, iter_planning_time, "planning_time_miliseconds")
            write_psql_format(fexec, iter_execution_time, "execution_time_miliseconds")
            
            cursor.execute("VACUUM expression, expression_input, expression_scalar, memo_group;")

    cursor.close()
    conn.close()
    print_color(f"\nTestes concluídos com sucesso! A gerar sumários estatísticos...", GREEN)

    # =====================================================================
    # BLOCO 3: GERAÇÃO DE SUMÁRIOS
    # =====================================================================
    generate_summary(output_dir, suffix="", header_name="total_time_miliseconds", 
                     out_filename="summary.txt", title_desc="TEMPO TOTAL (Arquitetura Original)")
    
    generate_summary(output_dir, suffix="_planning", header_name="planning_time_miliseconds", 
                     out_filename="summary_planning.txt", title_desc="TEMPO DE PLANEAMENTO (EXPLAIN)")
    
    generate_summary(output_dir, suffix="_execution", header_name="execution_time_miliseconds", 
                     out_filename="summary_execution.txt", title_desc="TEMPO DE EXECUÇÃO (EXPLAIN)")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Executa testes e avalia performance no PostgreSQL.")
    parser.add_argument("-d", "--data", type=str, default="data/jobBenchmark", help="Caminho para os dados do benchmark")
    parser.add_argument("-s", "--sql", type=str, default="sqlFiles", help="Caminho para a pasta de ficheiros SQL")
    parser.add_argument("-o", "--output", type=str, default="outputs/job/singleQueryTests", help="Caminho para outputs")
    parser.add_argument("-n", "--iterations", type=int, default=100, help="Número de iterações")
    
    args = parser.parse_args()
    main(args.data, args.sql, args.output, args.iterations)