from html import parser
import os
import sys
import argparse
import psycopg2
from psycopg2 import sql
from psycopg2.extensions import ISOLATION_LEVEL_AUTOCOMMIT, cursor
from pathlib import Path
import re
import statistics

def generate_summary(directory_path):
    target_dir = Path(directory_path)

    if not target_dir.exists() or not target_dir.is_dir():
        print(f"Erro: O diretório '{directory_path}' não foi encontrado.")
        return

    # Expressão regular para apanhar exatamente o formato do PostgreSQL
    time_pattern = re.compile(r"total_time_miliseconds\s*\n-+\s*\n\s*([0-9]+\.[0-9]+)")

    results = {}

    # 1. Processar ficheiros individuais das queries
    for filepath in target_dir.glob("q*a_memo.sql.txt"):
        query_name = filepath.name.split('_')[0]
        
        with open(filepath, 'r', encoding='utf-8') as f:
            content = f.read()
            
        matches = time_pattern.findall(content)
        times = [float(match) for match in matches]

        if times:
            results[query_name] = times

    # 2. Processar o ficheiro de execução simultânea (all.txt)
    all_txt_path = target_dir / "all.txt"
    all_times = []
    if all_txt_path.exists():
        with open(all_txt_path, 'r', encoding='utf-8') as f:
            content = f.read()
        matches = time_pattern.findall(content)
        all_times = [float(match) for match in matches]

    if not results and not all_times:
        print(f"Não foram encontrados tempos válidos nos ficheiros em {directory_path}.")
        return

    # Dicionário extra para guardar as médias de cada query individual
    query_means = {}
    
    summary_path = target_dir / "summary.txt"
    
    with open(summary_path, 'w', encoding='utf-8') as f:
        # --- SECÇÃO 1: Estatísticas por Query Individual ---
        if results:
            header = f"{'Query':<10} | {'Count':<7} | {'Min (ms)':<10} | {'Max (ms)':<10} | {'Média (ms)':<10} | {'Desvio Pad (ms)':<10}"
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

                # Guardar a média para usar nas estatísticas globais
                query_means[query] = t_mean

                row = f"{query:<10} | {count:<7} | {t_min:<10.3f} | {t_max:<10.3f} | {t_mean:<10.3f} | {t_std:<10.3f}"
                f.write(row + "\n")
                
            # --- SECÇÃO 2: Estatísticas Globais (Apenas das queries individuais) ---
            f.write("\n" + "-" * 75 + "\n")
            f.write("ESTATÍSTICAS GLOBAIS (Baseadas nas médias das queries individuais)\n")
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

        # --- SECÇÃO 3: Estatísticas da Execução Simultânea (all.txt) ---
        if all_times:
            count = len(all_times)
            t_min = min(all_times)
            t_max = max(all_times)
            t_mean = statistics.mean(all_times)
            t_std = statistics.stdev(all_times) if count > 1 else 0.0

            f.write("\n" + "-" * 75 + "\n")
            f.write("ESTATÍSTICAS DA EXECUÇÃO SIMULTÂNEA (all.txt)\n")
            f.write("=" * 75 + "\n")
            f.write(f"{'Contagem de Execuções:':<35} {count}\n")
            f.write(f"{'Tempo Mínimo:':<35} {t_min:.3f} ms\n")
            f.write(f"{'Tempo Máximo:':<35} {t_max:.3f} ms\n")
            f.write(f"{'Tempo Médio:':<35} {t_mean:.3f} ms\n")
            f.write(f"{'Desvio Padrão:':<35} {t_std:.3f} ms\n")
            
    print(f"Sucesso! Sumário estatístico gerado em: {summary_path}")


# Credenciais da Base de Dados (Ajusta a password se necessário)
DB_CONFIG = {
    "host": "localhost",
    "port": 5432,
    "dbname": "optd",
    "user": "optd",
    "password": "password" # Preenche se o teu contentor exigir password
}

# Cores para o terminal
CYAN, YELLOW, RED, GREEN, RESET = "\033[96m", "\033[93m", "\033[91m", "\033[92m", "\033[0m"

def print_color(text, color):
    print(f"{color}{text}{RESET}")

def execute_sql_file(cursor, filepath):
    """Lê um ficheiro SQL do disco e executa-o diretamente na base de dados."""
    if not os.path.exists(filepath):
        print_color(f"[ERRO] Ficheiro não encontrado: {filepath}", RED)
        sys.exit(1)
        
    cursor.execute(open(filepath, "r", encoding='utf-8',newline='\n').read()) 

def write_psql_format(file_handle, time_value):
    """Imita o output exato do psql para não quebrar o script de estatísticas."""
    file_handle.write(" total_time_miliseconds \n")
    file_handle.write("--------------------\n")
    file_handle.write(f"           {time_value:.3f}\n")
    file_handle.write("(1 row)\n\n")

def main(data_path, sql_files, output_dir, n_iterations):
    Path(output_dir).mkdir(parents=True, exist_ok=True)

    print_color("A tentar ligar à base de dados...", CYAN)
    try:
        conn = psycopg2.connect(**DB_CONFIG)
        # Modo Autocommit é OBRIGATÓRIO para poder executar o comando VACUUM
        conn.set_isolation_level(ISOLATION_LEVEL_AUTOCOMMIT)
        cursor = conn.cursor()
    except Exception as e:
        print_color(f"[ERRO FATAL] Não foi possível ligar ao PostgreSQL: {e}", RED)
        print_color("Verifica se o contentor está a correr e com a porta 5432 mapeada (-p 5432:5432).", RED)
        sys.exit(1)

    print_color("A executar o modelo de custos base...", CYAN)
    execute_sql_file(cursor, f"{sql_files}/postgres/uuid_cost_model.sql")
    execute_sql_file(cursor, f"{sql_files}/memo_uuid.sql")
    execute_sql_file(cursor, f"{sql_files}/postgres/aux_tables.sql")

    target_folder = Path(f"{data_path}/jobInsertsv2")
    files = [f for f in target_folder.iterdir() if f.is_file() and f.name.endswith('.sql')]

    # Pré-carregar o ficheiro de exploração para a RAM
    #exploration_sql_path = f"{sql_files}/postgres/v2_wip_uuid_exploration_optd.sql"
    exploration_sql_path = f"{sql_files}/postgres/backup_exploration.sql"


    with open(exploration_sql_path, 'r', encoding='utf-8') as f:
        exploration_sql = f.read()

    # =====================================================================
    # BLOCO 1: TESTAR CADA QUERY INDIVIDUALMENTE
    # =====================================================================
    for file_path in files:
        file_name = file_path.name
        output_file = Path(output_dir) / f"{file_name}.txt"
        
        print_color(f"\n========================================", YELLOW)
        print_color(f"A processar ficheiro: {file_name}", YELLOW)
        print_color(f"========================================", YELLOW)

        # 1. Restore
        print("  -> A preparar schema/dados iniciais...")
        execute_sql_file(cursor, f"{sql_files}/restore.sql")
    
        # 2. Inserir dados da query
        try:
            execute_sql_file(cursor,str(file_path))
        except Exception as e:
            print_color(f"  [ERRO] Falha na preparação do {file_name}: {e}", RED)
            continue

        print(f"  -> A executar {n_iterations} iterações via conexão direta...")
        
        with open(output_file, "w", encoding="utf-8") as f:
            for i in range(n_iterations):
                # Executa a exploração
                # 1. Limpar as mensagens guardadas de iterações anteriores
                del conn.notices[:]

                cursor.execute(exploration_sql)
                
                # 3. Ler o output gerado à procura do nosso tempo
                for notice in conn.notices:
                    if 'TIME_RESULT:' in notice:
                        # Extrai o número do texto (ex: "TIME_RESULT:0.0152")
                        time_val = float(notice.split('TIME_RESULT:')[1].strip())
                        
                        # Continua a usar a tua função para manter o formato do summary.txt intacto
                        write_psql_format(f, time_val)

                # Executa a limpeza MVCC fora do bloco da transação da exploração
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
    all_output_file = Path(output_dir) / "all.txt"

    with open(all_output_file, "w", encoding="utf-8") as f:
        for i in range(n_iterations):
            del conn.notices[:]

            cursor.execute(exploration_sql)
            
            # 3. Ler o output gerado à procura do nosso tempo
            for notice in conn.notices:
                if 'TIME_RESULT:' in notice:
                    # Extrai o número do texto (ex: "TIME_RESULT:0.0152")
                    time_val = float(notice.split('TIME_RESULT:')[1].strip())
                    
                    # Continua a usar a tua função para manter o formato do summary.txt intacto
                    write_psql_format(f, time_val)

            # Executa a limpeza MVCC fora do bloco da transação da exploração
            cursor.execute("VACUUM expression, expression_input, expression_scalar, memo_group;")

    cursor.close()
    conn.close()
    print_color(f"\nTestes concluídos com sucesso! Resultados em: {output_dir}", GREEN)

    generate_summary(output_dir)

if __name__ == "__main__":
    # Configurar os argumentos da linha de comandos
    parser = argparse.ArgumentParser(description="Executa testes e avalia performance no PostgreSQL.")
    
    parser.add_argument("-d", "--data", type=str, default="data/jobBenchmark", 
                        help="Caminho para os dados do benchmark (predefinição: data/jobBenchmark)")
    
    parser.add_argument("-s", "--sql", type=str, default="sqlFiles", 
                        help="Caminho para a pasta de ficheiros SQL (predefinição: sqlFiles)")
    
    parser.add_argument("-o", "--output", type=str, default="outputs/job/singleQueryTests", 
                        help="Caminho para guardar os outputs e sumários (predefinição: outputs/job/singleQueryTests)")
    
    parser.add_argument("-n", "--iterations", type=int, default=100, 
                        help="Número de iterações de exploração por ficheiro (predefinição: 100)")
    
    args = parser.parse_args()
    
    # Chama a função main e passa-lhe as variáveis recolhidas
    main(args.data, args.sql, args.output, args.iterations)