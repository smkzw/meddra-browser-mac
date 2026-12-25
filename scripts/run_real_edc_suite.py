#!/usr/bin/env python3
"""Private-copy EDC suite. Inputs arrive via CLI; only aggregate results leave /tmp."""
import argparse, csv, hashlib, json, os, re, shutil, subprocess, tempfile, time, zipfile
from pathlib import Path
from xml.etree import ElementTree as ET
ROOT=Path(__file__).resolve().parents[1]
NS={'s':'http://schemas.openxmlformats.org/spreadsheetml/2006/main'}
def snapshot(paths):
    return {str(p):(p.stat().st_size,p.stat().st_mtime_ns,hashlib.sha256(p.read_bytes()).hexdigest()) for p in paths}
def neutral(value):
    text=value.lstrip()
    if text[:1] in ('=','+','-','@') or any(c in value[:len(value)-len(text)] for c in '\t\r\n'): return "'"+value
    return value
def reconcile(source, output):
    mappings=json.loads((output/'mapping.json').read_text())
    expected={}
    with zipfile.ZipFile(source) as z:
        strings=[]
        if 'xl/sharedStrings.xml' in z.namelist():
            with z.open('xl/sharedStrings.xml') as handle:
                for event,e in ET.iterparse(handle,events=['end']):
                    if e.tag.endswith('}si'): strings.append(''.join(t.text or '' for t in e.findall('.//s:t',NS)));e.clear()
        rels={r.attrib['Id']:r.attrib['Target'] for r in ET.fromstring(z.read('xl/_rels/workbook.xml.rels'))}
        names={s.attrib['name']:rels[s.attrib['{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id']] for s in ET.fromstring(z.read('xl/workbook.xml')).findall('s:sheets/s:sheet',NS)}
        expected_oid=set();oid_codes={};oid_rows={};directories=set()
        automatic={'AETERM','MHTERM','SHTERM','PRTRT','MHARSN','AHSP','PRTERM','AHTERM','ALRTERM','DSTERM'}
        for sheet,target in names.items():
            part=target.lstrip('/') if target.startswith('/') else os.path.normpath('xl/'+target)
            with z.open(part) as handle:
                for event,row in ET.iterparse(handle,events=['end']):
                    if not row.tag.endswith('}row'):continue
                    if int(row.attrib['r'])>8:break
                    header_keys=set()
                    for cell in row.findall('s:c',NS):
                        value=cell.findtext('s:v','',NS)
                        if cell.attrib.get('t')=='s':value=strings[int(value)] if value else ''
                        elif cell.attrib.get('t')=='inlineStr':value=''.join(t.text or '' for t in cell.findall('.//s:t',NS))
                        code=value.strip().upper()
                        header_keys.add(re.sub(r'[ _()（）]', '', code))
                        match=re.search(r'[（(\[]([A-Z][A-Z0-9_]*)[）)\]]',code)
                        if match:code=match[1]
                        if code in automatic or re.fullmatch(r"(AE|MH|SH|PR|AH|ALR)[0-9]+TERM|PR[0-9]+TRT|(AE|MH|SH|PR|AH|ALR)TERM[0-9]+|PRTRT[0-9]+",code):
                            column=0
                            for c in re.match('[A-Za-z]+',cell.attrib['r'])[0].upper():column=column*26+ord(c)-64
                            expected_oid.add((sheet,column-1));oid_codes[(sheet,column-1)]=code
                            oid_rows[(sheet,column-1)]=int(row.attrib['r'])
                    if int(row.attrib['r'])==1 and header_keys & {'FORMNAME','表单名称','页面名称','变量名','变量名称','VARIABLENAME'} and header_keys & {'FORMOID','SHEETNAMEFORMOID','SHEET名称表单编号','代码','序号','SASDATASETNAME','DOMAIN','DATASET','变量说明','VARIABLELABEL'}:
                        directories.add(sheet)
                    row.clear()
        # OIDs listed as values in a data dictionary are not clinical columns.
        expected_oid={key for key in expected_oid if key[0] not in directories}
        selected={(m['sheet'],m['column']) for m in mappings}
        assert expected_oid.issubset(selected),'AUTOMATIC_OID_COLUMN_MISSING:'+','.join(sorted({oid_codes[p] for p in expected_oid-selected}))
        # Never echo a guessed header from an unverified data row.
        assert not any(sheet in directories for sheet,_ in selected),'DIRECTORY_SELECTED'
        assert selected == expected_oid,'UNEXPECTED_AUTOMATIC_COLUMN'
        recommendations={}
        for mapping in mappings:
            key=(mapping['sheet'],mapping['column'])
            assert mapping['headerEnd']==oid_rows[key],'HEADER_ROW_MISMATCH'
            recommendations.setdefault(mapping['sheet'],[]).append(oid_codes[key])
            target=names[mapping['sheet']]
            part=target.lstrip('/') if target.startswith('/') else os.path.normpath('xl/'+target)
            with z.open(part) as handle:
                for event,row in ET.iterparse(handle,events=['end']):
                    if not row.tag.endswith('}row'): continue
                    number=int(row.attrib['r'])
                    if number>mapping['headerEnd']:
                        for cell in row.findall('s:c',NS):
                            ref=cell.attrib['r'];column=0
                            for char in re.match('[A-Za-z]+',ref)[0].upper(): column=column*26+ord(char)-64
                            if column-1 != mapping['column']: continue
                            value=cell.findtext('s:v','',NS);kind=cell.attrib.get('t')
                            if kind=='s':value=strings[int(value)] if value else ''
                            elif kind=='inlineStr':value=''.join(t.text or '' for t in cell.findall('.//s:t',NS))
                            elif kind=='b':value='TRUE' if value=='1' else 'FALSE'
                            elif kind=='e':value='[ExcelError] '+value
                            if value.strip():expected[(mapping['sheet'],column,number)]=neutral(value)
                    row.clear()
    observed={};counts=[]
    for name in ['coded.csv','exceptions.csv']:
        count=0
        with (output/'bundle'/name).open(encoding='utf-8-sig',newline='') as f:
            for row in csv.DictReader(f):
                key=(row['来源Sheet'],int(row['来源列']),int(row['原始行号']))
                assert key not in observed,'DUPLICATE_POSITION'
                observed[key]=row['原词'];count+=1
                for value in row.values(): assert not value.lstrip().startswith(('=','+','-','@')),'FORMULA_UNSAFE'
        counts.append(count)
    assert expected and observed==expected,'SOURCE_EXPORT_MISMATCH'
    return dict(independentReconciliation=True,recommended=recommendations,directorySheets=len(directories),
                directoryRows=sum(sheet in directories for sheet,_,_ in observed),codedRows=counts[0],exceptionRows=counts[1],sourceNonempty=len(expected),expectedOIDColumns=len(expected_oid),missingOIDColumns=len(expected_oid-selected),formulaNeutralization=True,roles={role:sum(m['role']==role for m in mappings) for role in sorted({m['role'] for m in mappings})})
def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--dictionary-root',type=Path,required=True);p.add_argument('--input-manifest',type=Path,required=True);p.add_argument('--report',type=Path,required=True);a=p.parse_args()
    inputs=[Path(s) for s in json.loads(a.input_manifest.read_text())]
    compile=subprocess.run(['swift','build','-c','release','--product','MedDRABenchmark'],cwd=ROOT,capture_output=True,timeout=600)
    assert compile.returncode==0,'BENCHMARK_COMPILE_FAILED'
    originals=sorted(a.dictionary_root.rglob('*.asc'))+inputs
    before=snapshot(originals)
    result={'sourceASCCount':len(originals)-len(inputs),'samples':[]}
    try:
        with tempfile.TemporaryDirectory(prefix='meddra-v2-suite-',dir='/tmp') as tmp:
            work=Path(tmp);os.chmod(work,0o700)
            dictionary=work/'dictionary';dictionary.mkdir()
            for original in originals[:-len(inputs)]:
                target=dictionary/original.relative_to(a.dictionary_root)
                target.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(original,target)
            index=work/'index.mdx2';benchmark=ROOT/'.build/release/MedDRABenchmark'
            built=subprocess.run([benchmark,'build',index,dictionary],capture_output=True,text=True,timeout=600)
            assert built.returncode==0,'BUILD_FAILED'
            result['build']=[line for line in built.stdout.splitlines() if line.startswith('BUILD ')]
            for number,source in enumerate(inputs,1):
                sample=work/f'sample-{number}';sample.mkdir(mode=0o700)
                copy=sample/'listing.xlsx';shutil.copy2(source,copy);copy.chmod(0o400)
                run=subprocess.run([benchmark,'edc',copy,index,sample],capture_output=True,text=True,timeout=600)
                stats={'sample':number}
                if run.returncode:
                    stats.update(error='EDC_PIPELINE_FAILED',exitCode=run.returncode)
                    try: stats.update(json.loads(run.stdout))
                    except Exception: pass
                else:
                    stats.update(json.loads(run.stdout));
                    try:stats.update(reconcile(copy,sample))
                    except Exception as error:
                        reason=str(error)
                        safe=reason if reason.startswith('AUTOMATIC_OID_COLUMN_MISSING:') or reason in {'DIRECTORY_SELECTED','UNEXPECTED_AUTOMATIC_COLUMN','HEADER_ROW_MISMATCH','SOURCE_EXPORT_MISMATCH','DUPLICATE_POSITION','FORMULA_UNSAFE'} else 'INDEPENDENT_RECONCILIATION_FAILED'
                        stats.update(independentReconciliation=False,error=safe)
                result['samples'].append(stats)
                print(json.dumps(stats),flush=True)
                shutil.rmtree(sample)
            # A separate synthetic input tests privacy exclusion without altering any real workbook.
            privacy=work/'privacy';privacy.mkdir(mode=0o700)
            sentinel=privacy/'sentinel.csv'
            markers=[f'PRIVATE_SENTINEL_{i}' for i in range(8)]
            sentinel.write_text('AETERM,姓名,生日,出生年月,姓名缩写,电话,身份证号,SUBJINIT,EMAIL\nNausea,'+','.join(markers)+'\n')
            probe=subprocess.run([benchmark,'edc',sentinel,index,privacy],capture_output=True,text=True,timeout=120)
            assert probe.returncode==0,'PRIVACY_PROBE_FAILED'
            delivered=[privacy/'draft.json',*(privacy/'bundle').glob('*')]
            leaks=sum(marker.encode() in file.read_bytes() for file in delivered for marker in markers)
            result['syntheticPrivacySentinelLeaks']=leaks
            assert leaks==0,'PRIVACY_SENTINEL_LEAK'
            shutil.rmtree(privacy)
            path_file=work/'path-oracle.json'
            paths=subprocess.run([benchmark,'paths',index,path_file],capture_output=True,text=True,timeout=120)
            assert paths.returncode==0,'PATH_BENCHMARK_FAILED'
            actual=json.loads(path_file.read_text());expected=set()
            # Independent ASC parser; no production index/helper used for the expected set.
            asc=next(x for x in dictionary.rglob('mdhier.asc') if ('29_1' in str(x) or '291' in str(x)) and not any('\u3400'<=c<='\u9fff' for c in x.with_name('soc.asc').read_text(encoding='utf-8-sig')))
            with asc.open(encoding='utf-8-sig') as f:
                for line in f:
                    fields=line.rstrip('\r\n').split('$')
                    if len(fields)>11 and int(fields[3])==actual['soc']:
                        expected.add(tuple([int(fields[i]) for i in range(4)]+[int(fields[11]=='Y')]))
            observed=[tuple(x) for x in actual['paths']]
            result['paths']={'measurement':paths.stdout.strip(),'independentSetEqual':set(observed)==expected,'noDuplicates':len(observed)==len(set(observed))}
            assert result['paths']['independentSetEqual'] and result['paths']['noDuplicates'],'PATH_ORACLE_MISMATCH'
            env=dict(os.environ,MEDDRA_CACHE_DIR=str(work),MEDDRA_BENCHMARK_ROOT=str(dictionary),MEDDRA_BENCHMARK_CACHE=str(work),MEDDRA_EXISTING_INDEX=str(index))
            tests=subprocess.run(['swift','test','-c','release'],cwd=ROOT,env=env,capture_output=True,text=True,timeout=600)
            result['testsExitCode']=tests.returncode
            result['testsExecuted']=max([int(x) for x in re.findall(r'Executed (\d+) tests',tests.stdout)] or [0])
            result['testsSkipped']=max([int(x) for x in re.findall(r'with (\d+) tests? skipped',tests.stdout)] or [0])
            result['testSummary']=[line.strip() for line in tests.stdout.splitlines() if 'Executed ' in line or 'GOLDEN' in line or 'MDX2_BASELINE' in line]
            golden=subprocess.run([benchmark,'query',index,ROOT/'Tests/MedDRACoreTests/Resources/golden_clinical_queries.json'],capture_output=True,text=True,timeout=120)
            result['query']=[line for line in golden.stdout.splitlines() if line.startswith(('READER ','GOLDEN '))]
            assert golden.returncode==0,'GOLDEN_FAILED'
            metrics=next(line for line in golden.stdout.splitlines() if line.startswith('GOLDEN '))
            numbers=dict(re.findall(r'(recall1|recall5|mrr|compoundMiss|unsafe)=([0-9.]+)',metrics))
            result['goldenNoRegression']=float(numbers['recall1'])>=0.9904761904761905 and float(numbers['recall5'])>=1.0 and float(numbers['mrr'])>=0.9928571428571429 and float(numbers['compoundMiss'])==0 and float(numbers['unsafe'])==0
    finally:
        result['sourceIntegrityUnchanged']=before==snapshot(originals)
        result['temporaryCopiesRemoved']=not Path(tmp).exists() if 'tmp' in locals() else True
        a.report.write_text(json.dumps(result,indent=2)+'\n')
    assert result['sourceIntegrityUnchanged'],'SOURCE_INTEGRITY_CHANGED'
    assert all(s.get('independentReconciliation') and s['directoryRows']==0 for s in result['samples']),'EDC_ACCEPTANCE_FAILED'
    assert result.get('testsExecuted',0)>0 and result.get('testsExitCode')==0 and result.get('testsSkipped')==0,'TEST_ACCEPTANCE_FAILED'
    assert result.get('goldenNoRegression'),'GOLDEN_REGRESSION'
if __name__=='__main__':main()
